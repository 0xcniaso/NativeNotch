// SPDX-License-Identifier: GPL-3.0-only
// Adapted and modified on 2026-12-26. See NOTICE.md for attribution and changes.

import AppKit
import ImageIO
import MediaWire
import SwiftUI

@MainActor @Observable
final class Playback {
    enum Presentation: Equatable { case hidden, compact, expanded }

    var hovering = false
    var showsKeyboardFocus = false
    private(set) var panelOccluded = false

    // Keep playback current while Mission Control hides the panel.
    func setPanelOccluded(_ hidden: Bool) {
        guard panelOccluded != hidden else { return }
        panelOccluded = hidden
        if hidden {
            hovering = false
            collapse()
        } else {
            updateCollapsed()
        }
    }

    private(set) var fullScreen = false
    func setFullScreen(_ hidden: Bool) {
        guard fullScreen != hidden else { return }
        fullScreen = hidden
        if hidden {
            hovering = false
            collapse()
        }
        observeBrowser()
        updateCollapsed()
        updateSpectrum()
        presentationChanged?()
    }
    var detached: Bool { notchHeight == 0 }
    var textScale: CGFloat = 1
    var unavailable = false
    var menuOpen = false
    var scrubbing = false
    private(set) var favorite: Bool?
    private(set) var repeatUnavailable = false
    @ObservationIgnored private var frontmost: String?
    @ObservationIgnored private var tabMatches: Bool?
    @ObservationIgnored private var browserCheck: Task<Void, Never>?
    @ObservationIgnored private var controlCheck: Task<Void, Never>?
    @ObservationIgnored private var favoriteWrite: Task<Void, Never>?

    private(set) var accent: Color = .white

    let spectrum = SpectrumTap()
    var spectrumEnabled = false { didSet { updateSpectrum() } }
    @ObservationIgnored var requestAutomation: ((Player) -> Void)?
    private(set) var track: PlaybackSnapshot? { didSet { updateSpectrum() } }
    struct TrackLabel: Equatable {
        let id: String
        let title: String
        let artist: String
        let explicit: Bool
        let lossless: Bool

        init(_ track: PlaybackSnapshot) {
            explicit = track.features.explicit
            lossless = track.features.lossless || track.localALAC
            id = track.trackID
            title = track.title
            artist = track.artist.isEmpty && !track.musicLive ? track.player.name : track.artist
        }
    }
    private(set) var trackLabel: TrackLabel?
    @ObservationIgnored private var labelTimeout: Task<Void, Never>?
    @ObservationIgnored private(set) var turnNotBefore: TimeInterval = 0
    private(set) var artwork: NSImage?
    private(set) var awaitingArtwork = false
    @ObservationIgnored private var artworkData: Data?
    @ObservationIgnored private var artworkPlayer: Player?
    @ObservationIgnored private var artworkTimeout: Task<Void, Never>?
    private(set) var presentation: Presentation = .hidden { didSet { updateSpectrum() } }
    private(set) var notchWidth: CGFloat = 0
    private(set) var notchHeight: CGFloat = 0
    private(set) var reduceMotion: Bool

    let demo: Bool
    var presentationChanged: (() -> Void)?

    @ObservationIgnored private let automation = PlayerAutomation()
    @ObservationIgnored private let media: MediaClient
    var usingMediaRemote: Bool { track?.generation != nil }
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var demoShuffle = false
    @ObservationIgnored private var demoRepeat = RepeatMode.off
    enum Switch { case playback, shuffle, repeatMode }
    @ObservationIgnored private var commandWorker: Task<Void, Never>?
    private var commandPending: Bool { commandWorker != nil }
    @ObservationIgnored private var commands: [PlaybackCommand] = []
    @ObservationIgnored private var lastReported: PlaybackSnapshot?
    @ObservationIgnored private var seekHoldUntil: TimeInterval = 0
    @ObservationIgnored private var seekConfirmed = false
    @ObservationIgnored private var deferredSeek: Task<Void, Never>?
    @ObservationIgnored private var playbackHoldUntil: TimeInterval = 0
    @ObservationIgnored private var deferredPlayback: Task<Void, Never>?
    @ObservationIgnored private var shuffleHoldUntil: TimeInterval = 0
    @ObservationIgnored private var repeatHoldUntil: TimeInterval = 0
    @ObservationIgnored private var demoIndex = 0
    @ObservationIgnored private var artworkCheckedAt: TimeInterval = 0

    init(demo: Bool, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
         media: MediaClient = MediaClient()) {
        self.demo = demo
        self.reduceMotion = reduceMotion
        self.media = media
    }

    var expandedSize: CGSize {
        CGSize(width: max(352, notchWidth + 168) + 108 * (textScale - 1),
               height: headerTop + headerHeight + 104 + 14 * (textScale - 1))
    }

    var headerTop: CGFloat { detached ? 20 : max(28, notchHeight - 4) }
    var headerHeight: CGFloat { max(62, (trackLabel?.lossless == true ? 58 : 42) * textScale + 8) }
    let coverSize: CGFloat = 62
    var headerInset: CGFloat { 22 }

    @ObservationIgnored var poseChanged: ((IslandPose) -> Void)?
    @ObservationIgnored private var transitionID = 0
    @ObservationIgnored var didFinishClosing: (() -> Void)?

    func setGeometry(width: CGFloat, height: CGFloat) {
        notchWidth = width
        notchHeight = height
        updateSpectrum()
    }

    var spectrumSource: String? {
        guard spectrumEnabled, presentation != .hidden, !fullScreen, !panelOccluded, !demo, !reduceMotion, !displaySleeping,
              !detached || presentation == .expanded,
              let track, track.isPlaying else { return nil }
        return track.player.rawValue
    }

    private func updateSpectrum() {
        spectrum.select(spectrumSource)
    }

    func start() {
        displaySleeping = false
        if demo {
            update(demoTrack(playing: true, position: 56))
        } else {
            startMedia()
            refresh()
        }
    }

    private func startMedia() {
        guard !demo, LaunchOptions.current.useMediaRemote else { return }
        media.onState = { [weak self] value in self?.receiveRemote(value) }
        media.start()
    }

    func stop() {
        revealLabel()
        commandWorker?.cancel()
        commandWorker = nil
        resetCommands()
        polling?.cancel()
        browserCheck?.cancel()
        controlCheck?.cancel()
        media.stop()
    }

    private func receiveRemote(_ value: PlaybackSnapshot?) {
        guard !demo, !displaySleeping else { return }
        if let value {
            polling?.cancel()
            polling = nil
            unavailable = false
            if value.player.activeTabCode != nil, value.isPlaying, presentation == .hidden,
               track?.isPlaying != true || track?.trackID != value.trackID,
               let active = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
                // Resolve the new tab and source together, without presenting the old track.
                frontmost = active
            }
            update(value)
        } else {
            // An empty session can recover while the local fallback runs.
            if usingMediaRemote { update(nil) }
            if polling == nil { refresh() }
        }
    }

    private var displaySleeping = false

    func suspendForDisplay() {
        guard !displaySleeping else { return }
        displaySleeping = true
        stop()
        hovering = false
        showsKeyboardFocus = false
        panelOccluded = false
        fullScreen = false
        unavailable = false
        update(nil)
        collapse()
        revealLabel()
        artworkTimeout?.cancel()
        artwork = nil
        artworkData = nil
        artworkPlayer = nil
        awaitingArtwork = false
        accent = .white
        setGeometry(width: 0, height: 0)
    }

    func refresh() {
        guard !demo else { return }
        polling?.cancel()
        polling = nil
        guard !displaySleeping, !usingMediaRemote, !media.awaitingFirstState else { return }
        guard !runningPlayers.isEmpty else {
            unavailable = false
            update(nil)
            return
        }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = await self?.pollOnce() else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    private var runningPlayers: [Player] {
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return Player.allCases.filter { runningIDs.contains($0.rawValue) }
    }

    private func pollOnce() async -> Duration? {
        let running = runningPlayers
        guard !running.isEmpty else {
            unavailable = false
            update(nil)
            return nil
        }
        guard !commandPending else { return .seconds(1) }
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier.flatMap(Player.init(rawValue:))
        let retryArtwork = artwork == nil && ProcessInfo.processInfo.systemUptime - artworkCheckedAt > 20
        if retryArtwork { artworkCheckedAt = ProcessInfo.processInfo.systemUptime }
        let result = await automation.read(
            running: running, current: track?.player, frontmost: frontmost,
            artworkFor: retryArtwork ? nil : track?.trackID
        )
        guard !Task.isCancelled, !commandPending else { return .seconds(1) }
        unavailable = result.unavailable
        update(result.track)
        return .seconds(result.track?.isPlaying == true || presentation == .expanded ? 2 : 5)
    }

    func requestAutomationIfNeeded(_ player: Player) async {
        guard await automation.requestAccessIfNeeded(player), !displaySleeping else { return }
        refresh()
        if track?.player.rawValue == player.rawValue {
            observeBrowser()
            refreshPlayerControl()
        }
    }

    func reloadPermissions(audio: Bool) {
        guard !displaySleeping, !demo else { return }
        if audio {
            spectrum.select(nil)
            updateSpectrum()
        } else {
            refresh()
            observeBrowser()
            refreshPlayerControl()
        }
    }

    func updateAccessibility() {
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion { revealLabel() }
        updateSpectrum()
        presentationChanged?()
    }

    func show() {
        guard !displaySleeping, !fullScreen, !panelOccluded else { return }
        guard presentation != .expanded else { return }
        setPresentation(.expanded)
        if !demo, let track, Player.automationTargets.contains(track.player),
           track.player.activeTabCode != nil || !track.suppressPlayerSettings {
            requestAutomation?(track.player)
        }
        refreshPlayerControl()
        if !demo { refresh() }
    }

    func collapse() {
        scrubbing = false
        revealLabel()
        setPresentation(collapsedPresentation)
    }

    func setFrontmost(_ bundle: String?) {
        guard frontmost != bundle else { return }
        frontmost = bundle
        observeBrowser()
        updateCollapsed()
    }

    private var collapsedPresentation: Presentation {
        guard !displaySleeping, !panelOccluded, let track, track.isPlaying else { return .hidden }
        guard !demo, track.player.rawValue == frontmost else { return .compact }
        if track.player.activeTabCode != nil {
            // Do not create a compact island while the first tab query is in flight.
            guard let tabMatches else { return presentation == .compact ? .compact : .hidden }
            return tabMatches ? .hidden : .compact
        }
        return .hidden
    }

    private func updateCollapsed() {
        if presentation != .expanded { setPresentation(collapsedPresentation) }
    }

    // Only compare titles when the browser is in front.
    private func observeBrowser() {
        browserCheck?.cancel()
        tabMatches = nil
        guard !demo, !displaySleeping, !fullScreen, let track, track.isPlaying,
              track.player.rawValue == frontmost, track.player.activeTabCode != nil else { return }
        browserCheck = Task { [weak self, automation] in
            var confirmMismatch = self?.presentation == .hidden
            while !Task.isCancelled {
                let state = await automation.localState(for: track)
                guard !Task.isCancelled, self != nil else { return }
                guard case .activeTab(let title) = state else {
                    self?.setTabMatches(false)
                    return
                }
                let matches = Self.matchesTab(title, media: track.title)
                // Chrome can publish the video metadata before its new page title.
                if confirmMismatch && !matches {
                    confirmMismatch = false
                    try? await Task.sleep(for: .milliseconds(150))
                    continue
                }
                confirmMismatch = false
                self?.setTabMatches(matches)
                try? await Task.sleep(for: .milliseconds(850), tolerance: .milliseconds(100))
            }
        }
    }

    static func matchesTab(_ tab: String, media: String) -> Bool {
        let title = media.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        var page = tab.trimmingCharacters(in: .whitespacesAndNewlines)
        if page == title { return true }
        for suffix in [" - YouTube", " - YouTube Music"] where page.hasSuffix(suffix) {
            page.removeLast(suffix.count)
            if let count = page.prefixMatch(of: /^\([0-9]+\)\s+/) { page.removeFirst(count.0.count) }
            return page == title
        }
        return false
    }

    func setTabMatches(_ matches: Bool) {
        guard tabMatches != matches else { return }
        tabMatches = matches
        updateCollapsed()
    }

    private func refreshPlayerControl() {
        controlCheck?.cancel()
        guard !demo, presentation == .expanded, let track, !track.suppressPlayerSettings, favoriteWrite == nil,
              track.player == .music || (track.player == .spotify && track.generation != nil) else { return }
        controlCheck = Task { [weak self, automation] in
            guard !Task.isCancelled else { return }
            let result = await automation.localState(for: track)
            guard !Task.isCancelled, let self, self.track?.trackID == track.trackID else { return }
            guard case let .settings(shuffle, mode, starred, localALAC) = result else {
                if result == .needsConsent {
                    self.track?.shuffle = nil
                    self.track?.repeatMode = nil
                    lastReported?.shuffle = nil
                    lastReported?.repeatMode = nil
                    favorite = nil
                }
                return
            }
            favorite = starred
            if self.track?.localALAC != localALAC {
                self.track?.localALAC = localALAC
                if labelTimeout == nil { syncLabel(changed: false) }
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now >= shuffleHoldUntil {
                self.track?.shuffle = shuffle
                lastReported?.shuffle = shuffle
            }
            if now >= repeatHoldUntil {
                self.track?.repeatMode = mode
                lastReported?.repeatMode = mode
            }
        }
    }

    func toggleFavorite() {
        guard let track, track.player == .music, !track.suppressPlayerSettings, let favorite else { return }
        self.favorite = !favorite
        guard !demo, favoriteWrite == nil else { return }
        controlCheck?.cancel()
        favoriteWrite = Task {
            var confirmed = favorite
            while !Task.isCancelled, let desired = self.favorite, desired != confirmed {
                let result = await automation.localState(for: track, setFavorite: desired)
                guard !Task.isCancelled, self.track?.trackID == track.trackID else { return }
                guard result == .favorite(desired) else {
                    self.favorite = confirmed
                    break
                }
                confirmed = desired
            }
            favoriteWrite = nil
            refreshPlayerControl()
        }
    }

    func openSource() {
        guard !demo, let player = track?.player else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: player.rawValue)
            .first?.activate()
        collapse()
    }

    // Queue absolute targets so late replies cannot undo a second click.
    func press(_ control: Switch) {
        guard let track else { return }
        switch control {
        case .playback: perform(.playing(!track.isPlaying))
        case .shuffle:
            if let value = track.shuffle { perform(.shuffle(!value)) }
        case .repeatMode:
            if let next = track.nextRepeatMode { perform(.repeatMode(next)) }
        }
    }

    private func resetCommands(keepingSkips: Bool = false) {
        cancelDeferredPlayback()
        favoriteWrite?.cancel()
        favoriteWrite = nil
        commands.removeAll { !keepingSkips || !$0.isSkip }
        playbackHoldUntil = 0
        shuffleHoldUntil = 0
        repeatHoldUntil = 0
        resetSeek()
        lastReported = nil
    }

    // Step from the fractional playback position for both keyboard and VoiceOver.
    func stepPosition(forward: Bool) {
        guard let track, !scrubbing else { return }
        perform(.seek(track.position() + (forward ? 5 : -5)))
    }

    func perform(_ request: PlaybackCommand) {
        guard var current = track, !displaySleeping, current.features.allows(request) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let command: PlaybackCommand
        switch request {
        case .playing(let play):
            cancelDeferredPlayback()
            current.position = current.position(at: now)
            current.clockCorrection = 0
            current.sampledAt = now
            current.isPlaying = play
            playbackHoldUntil = .infinity
            track = current
            observeBrowser()
            updateCollapsed()
            command = request
        case .shuffle(let enabled):
            guard current.shuffle != nil else { return }
            controlCheck?.cancel()
            shuffleHoldUntil = .infinity
            track?.shuffle = enabled
            if demo { demoShuffle = enabled }
            command = request
        case .repeatMode(let mode):
            guard !repeatUnavailable, current.nextRepeatMode != nil,
                  mode != .one || current.player == .music else { return }
            controlCheck?.cancel()
            repeatHoldUntil = .infinity
            track?.repeatMode = mode
            if demo { demoRepeat = mode }
            command = request
        case .seek(let value):
            guard value.isFinite, current.duration > 0 else { return }
            resetSeek()
            current.position = min(max(0, value), current.duration)
            current.clockCorrection = 0
            current.sampledAt = now
            seekHoldUntil = .infinity
            track = current
            command = .seek(current.position)
        case .previous, .next:
            if demo {
                demoIndex = 1 - demoIndex
                update(demoTrack(playing: current.isPlaying, position: 0))
            }
            command = request
        }
        guard !demo else { return }

        // Preserve the order and number of skips. Intermediate settings and
        // scrub positions can be replaced by the latest target.
        if !command.isSkip {
            commands.removeAll { $0.replaced(by: command) }
        }
        commands.append(command)
        guard !commandPending else { return }
        polling?.cancel()
        commandWorker = Task { [weak self] in await self?.sendCommands() }
    }

    private func sendCommands() async {
        while !commands.isEmpty, let target = track, !Task.isCancelled {
            let command = commands.removeFirst()
            let accepted: Bool
            if !target.features.allows(command) {
                accepted = false
            } else if let generation = target.remoteGeneration(for: command) {
                let sent = await media.perform(command, generation: generation)
                // Only retry an explicitly rejected skip. A timeout may follow a successful skip.
                if !sent, !Task.isCancelled, command.isSkip, media.rejectedStaleCommand,
                   let latest = track, latest.player == target.player, latest.features.allows(command),
                   let next = latest.generation, next != generation {
                    accepted = await media.perform(command, generation: next)
                } else { accepted = sent }
            } else {
                accepted = await automation.perform(command, player: target.player)
            }
            guard !Task.isCancelled else { return }
            guard track?.trackID == target.trackID,
                  !commands.contains(where: { $0.replaced(by: command) }) else { continue }
            let until = accepted ? ProcessInfo.processInfo.systemUptime + 0.20 : 0
            switch command {
            case .playing:
                playbackHoldUntil = until
                if !accepted { restorePlayback() }
            case .shuffle(let desired):
                shuffleHoldUntil = until
                if accepted {
                    lastReported?.shuffle = desired
                } else {
                    track?.shuffle = lastReported?.shuffle
                    refreshPlayerControl()
                }
            case .repeatMode(let desired):
                repeatHoldUntil = until
                if accepted {
                    lastReported?.repeatMode = desired
                } else {
                    track?.repeatMode = lastReported?.repeatMode
                    // Spotify can advertise Shuffle and Repeat with the same flag.
                    // Don't offer a rejected action again for this item.
                    if target.player == .spotify { repeatUnavailable = true }
                    refreshPlayerControl()
                }
            case .seek:
                // Dispatch can precede the clock update.
                seekHoldUntil = accepted ? ProcessInfo.processInfo.systemUptime + 1.5 : 0
                if !accepted { restoreClock() }
            case .previous, .next: break
            }
        }
        guard !Task.isCancelled else { return }
        commandWorker = nil
        refresh()
    }

    private func resetSeek() {
        deferredSeek?.cancel()
        deferredSeek = nil
        seekHoldUntil = 0
        seekConfirmed = false
    }

    // The 250 ms readback may still report the old clock or an intermediate
    // position. Compare both clocks at the same instant, even during playback.
    private func holdSeek(_ report: PlaybackSnapshot, current: PlaybackSnapshot, now: TimeInterval) -> Bool {
        guard seekHoldUntil > 0 else { return false }
        guard now < seekHoldUntil, report.features.seek, report.duration > 0 else {
            resetSeek()
            return false
        }
        if seekHoldUntil == .infinity { return true }
        if abs(report.position(at: now) - current.position(at: now)) <= 0.4 {
            deferredSeek?.cancel()
            deferredSeek = nil
            // Briefly reject out-of-order echoes after an early confirmation.
            if !seekConfirmed { seekHoldUntil = min(seekHoldUntil, now + 0.35) }
            seekConfirmed = true
            return false
        }
        if !seekConfirmed && deferredSeek == nil {
            // An ignored seek may produce just one conflicting update. Return
            // to that clock once, even if the player sends nothing further.
            let remaining = seekHoldUntil - now
            deferredSeek = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.deferredSeek = nil
                self.seekHoldUntil = 0
                self.restoreClock()
            }
        }
        return true
    }

    private func cancelDeferredPlayback() {
        deferredPlayback?.cancel()
        deferredPlayback = nil
    }

    // The 250 ms readback may still be stale. Allow 300 ms beyond the initial
    // 200 ms hold without extending the deadline on each report.
    private func holdPlayback(_ reported: Bool, current: Bool, now: TimeInterval) -> Bool {
        if playbackHoldUntil == .infinity { return true }
        let deadline = playbackHoldUntil + 0.30
        guard playbackHoldUntil > 0, now < deadline, reported != current else {
            cancelDeferredPlayback()
            return false
        }
        if deferredPlayback == nil {
            let remaining = deadline - now
            deferredPlayback = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.deferredPlayback = nil
                self.restorePlayback()
            }
        }
        return true
    }

    private func restorePlayback() {
        guard let lastReported, lastReported.trackID == track?.trackID else { return }
        track?.isPlaying = lastReported.isPlaying
        if ProcessInfo.processInfo.systemUptime >= seekHoldUntil { restoreClock() }
        observeBrowser()
        updateCollapsed()
    }

    private func restoreClock() {
        guard let lastReported, var current = track else { return }
        let now = ProcessInfo.processInfo.systemUptime
        current.position = lastReported.position(at: now)
        current.sampledAt = now
        current.clockCorrection = 0
        track = current
    }

    // Only the label waits for artwork. Commands already target the new track.
    private func syncLabel(changed: Bool) {
        guard presentation == .expanded, !reduceMotion, !demo, artwork != nil,
              trackLabel != nil else { revealLabel(); return }
        if !changed, labelTimeout == nil {
            // A player can correct its metadata without replacing the item.
            let latest = track.map(TrackLabel.init)
            if trackLabel != latest { trackLabel = latest }
            return
        }
        if awaitingArtwork {
            guard changed else { return }
            labelTimeout?.cancel()
            let deadline = ContinuousClock.now + .milliseconds(500)
            labelTimeout = Task { [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.revealLabel(beforeTurn: true)
            }
        } else {
            revealLabel(beforeTurn: true)
        }
    }

    private func revealLabel(beforeTurn: Bool = false) {
        labelTimeout?.cancel()
        labelTimeout = nil
        let next = track.map(TrackLabel.init)
        if trackLabel != next { trackLabel = next }
        // Six frames at 60 Hz between the new label and the beginning of the turn.
        turnNotBefore = beforeTurn && next != nil ? ProcessInfo.processInfo.systemUptime + 0.1 : 0
    }

    // Keep the previous cover through the helper’s one-second artwork retry.
    private func updateArtwork(_ snapshot: PlaybackSnapshot?) {
        let changed = track?.trackID != snapshot?.trackID
        if changed { artworkCheckedAt = ProcessInfo.processInfo.systemUptime }
        // A cover may bridge a skip in one player, never a handoff to another.
        if let source = snapshot?.player, source != artworkPlayer {
            artworkPlayer = source
            artwork = nil
            artworkData = nil
            accent = .white
        }
        if let data = snapshot?.artwork, data == artworkData {
            artworkTimeout?.cancel()
            awaitingArtwork = false
        } else if let data = snapshot?.artwork, let image = Self.thumbnail(from: data) {
            artworkTimeout?.cancel()
            awaitingArtwork = false
            artworkData = data
            artwork = image
            accent = Color(nsColor: image.accentColor)
        } else if changed && !demo {
            artworkTimeout?.cancel()
            awaitingArtwork = true
            artworkTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { return }
                artwork = nil
                artworkData = nil
                accent = .white
                awaitingArtwork = false
            }
        } else if demo {
            accent = .orange
        }
    }

    func update(_ snapshot: PlaybackSnapshot?) {
        let changed = track?.trackID != snapshot?.trackID
        let settingsChanged = track?.suppressPlayerSettings != snapshot?.suppressPlayerSettings
        let samePlayer = track?.player == snapshot?.player
        let confirmedShuffle = lastReported?.shuffle
        let confirmedRepeat = lastReported?.repeatMode
        if changed {
            resetCommands(keepingSkips: samePlayer && track?.generation != nil && snapshot?.generation != nil)
        }
        updateArtwork(snapshot)
        var incoming = snapshot
        incoming?.artwork = nil
        if let snapshot, snapshot.generation != nil, Player.allCases.contains(snapshot.player) {
            incoming?.shuffle = samePlayer ? confirmedShuffle : nil
            incoming?.repeatMode = samePlayer ? confirmedRepeat : nil
        }
        if incoming?.features.queueRestricted == true {
            incoming?.shuffle = nil
            incoming?.repeatMode = nil
        }
        lastReported = incoming
        if let track, let snapshot, !changed {
            if snapshot.player == .music, !snapshot.features.radio,
               snapshot.title == track.title, snapshot.artist == track.artist {
                incoming?.localALAC = track.localALAC
            }
            let now = ProcessInfo.processInfo.systemUptime
            let held = holdPlayback(snapshot.isPlaying, current: track.isPlaying, now: now)
            if held { incoming?.isPlaying = track.isPlaying }
            let seeking = holdSeek(snapshot, current: track, now: now)
            if held || now < playbackHoldUntil || seeking {
                let displayed = track.position(at: now)
                incoming?.position = displayed
                incoming?.sampledAt = now
                if seeking {
                    incoming?.rate = track.rate
                    if seekConfirmed {
                        lastReported?.position = displayed
                        lastReported?.sampledAt = now
                        lastReported?.rate = track.rate
                    }
                }
            }
            if !snapshot.suppressPlayerSettings {
                if now < shuffleHoldUntil { incoming?.shuffle = track.shuffle }
                if now < repeatHoldUntil { incoming?.repeatMode = track.repeatMode }
            }
        }
        let playbackChanged = track?.isPlaying != incoming?.isPlaying
        incoming?.reconcile(with: track)
        track = incoming
        syncLabel(changed: changed)
        if changed { repeatUnavailable = false }
        if changed || settingsChanged {
            favoriteWrite?.cancel()
            favoriteWrite = nil
            favorite = demo && snapshot?.player == .music && snapshot?.suppressPlayerSettings == false ? false : nil
            refreshPlayerControl()
        } else if usingMediaRemote, !commandPending {
            refreshPlayerControl()
        }
        if changed || playbackChanged { observeBrowser() }
        updateCollapsed()
    }

    private func setPresentation(_ next: Presentation) {
        guard next != presentation else { return }
        transitionID += 1
        let id = transitionID
        let duration = next == .expanded ? 0.32 : 0.26
        let animation: Animation? = reduceMotion ? nil : .smooth(duration: duration)
        withAnimation(animation, completionCriteria: .removed) {
            presentation = next
        } completion: { [weak self] in
            guard let self, self.transitionID == id, next != .expanded else { return }
            self.didFinishClosing?()
        }
        presentationChanged?()
    }

    private func demoTrack(playing: Bool, position: Double) -> PlaybackSnapshot {
        PlaybackSnapshot(
            player: .music, trackID: "preview-\(demoIndex)",
            title: demoIndex == 0 ? "Low Tide" : "Night Current",
            artist: "Coastal Study",
            duration: demoIndex == 0 ? 216 : 193, position: position, isPlaying: playing, shuffle: demoShuffle,
            repeatMode: demoRepeat
        )
    }

    private static func thumbnail(from data: Data) -> NSImage? {
        let imageOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 160
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, imageOptions),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

private extension PlaybackCommand {
    var isSkip: Bool { self == .next || self == .previous }

    func replaced(by other: Self) -> Bool {
        switch (self, other) {
        case (.playing, .playing), (.shuffle, .shuffle), (.repeatMode, .repeatMode), (.seek, .seek): true
        default: false
        }
    }
}

extension NSImage {
    /// Choose a dominant hue. Averaging complementary colors would yield gray.
    var accentColor: NSColor {
        guard let image = cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return .white }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        var weights = [CGFloat](repeating: 0, count: 12)
        var colors = [SIMD3<Double>](repeating: .zero, count: weights.count)
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 200 {
            let rgb = SIMD3(Double(pixels[i]), Double(pixels[i+1]), Double(pixels[i+2])) / 255
            let sample = NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
            let weight = sample.saturationComponent * sample.brightnessComponent
            guard weight > 0.08 else { continue }
            let bin = Int((sample.hueComponent * 12).rounded()) % 12
            weights[bin] += weight
            colors[bin] += rgb * weight
        }
        guard let peak = weights.max(), peak > 1, let bin = weights.firstIndex(of: peak) else { return .white }
        let rgb = colors[bin] / peak
        let color = NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
        let tint = NSColor(hue: color.hueComponent, saturation: min(0.40, color.saturationComponent * 0.48),
                           brightness: max(0.88, color.brightnessComponent), alpha: 1)
        // Preserve at least 6:1 against the black camera bridge.
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        for step in 0...10 {
            guard let c = tint.blended(withFraction: CGFloat(step) / 10, of: .white)?.usingColorSpace(.sRGB) else { break }
            let luminance = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
            if luminance >= 0.25 { return c }
        }
        return .white
    }
}
