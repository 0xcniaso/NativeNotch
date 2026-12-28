import CoreServices
import Foundation
import MediaWire

struct Player: Equatable, Sendable {
    let rawValue: String
    let name: String
    static let music = Player(bundle: "com.apple.Music", name: "Music")
    static let spotify = Player(bundle: "com.spotify.client", name: "Spotify")
    static let allCases = [music, spotify]
    static let automationTargets = allCases + [
        Player(bundle: "com.apple.Safari", name: "Safari"),
        Player(bundle: "com.google.Chrome", name: "Google Chrome")
    ]

    var activeTabCode: String? {
        switch rawValue {
        case "com.google.Chrome": "acTa"
        case "com.apple.Safari": "cTab"
        default: nil
        }
    }

    init(bundle: String, name: String) {
        self.rawValue = bundle
        self.name = name
    }

    init?(rawValue: String) {
        guard let player = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = player
    }

    var eventClass: OSType { fourCC(self == .music ? "hook" : "spfy") }
}

struct PlaybackSnapshot: Sendable {
    let player: Player
    let trackID: String
    let title: String
    let artist: String
    let duration: Double
    var position: Double
    var isPlaying: Bool
    var shuffle: Bool? = nil
    var repeatMode: RepeatMode?
    var sampledAt = ProcessInfo.processInfo.systemUptime
    var artwork: Data? = nil
    var generation: UInt64? = nil
    var rate = 1.0
    var clockCorrection = 0.0
    var features = PlaybackFeatures()
    var showsLive: Bool { features.live || (features.radio && duration <= 0) }
    var musicLive: Bool { player == .music && showsLive }
    var suppressPlayerSettings: Bool {
        if player == .spotify { return !features.allows(.shuffle(true)) }
        return musicLive
    }
    var localALAC = false

    var nextRepeatMode: RepeatMode? {
        guard features.allows(.repeatMode(.off)), Player.allCases.contains(player), let repeatMode else { return nil }
        switch repeatMode {
        case .off: return .all
        case .all: return player == .music ? .one : .off
        case .one: return .off
        }
    }

    func remoteGeneration(for command: PlaybackCommand) -> UInt64? {
        switch command {
        case .repeatMode: return nil
        case .shuffle where Player.allCases.contains(player): return nil
        default: return generation
        }
    }

    // Smooth clock drift over a second. Apply seeks immediately.
    mutating func reconcile(with previous: PlaybackSnapshot?) {
        guard let previous, trackID == previous.trackID, duration == previous.duration,
              previous.rate > 0, rate > 0 else { return }
        let displayed = previous.position(at: sampledAt)
        let drift = displayed - position
        guard abs(drift) <= min(0.4, rate * 0.5) else { return }
        if isPlaying {
            clockCorrection = drift
        } else {
            // Freeze the displayed frame, including a partially applied correction.
            position = displayed
            clockCorrection = 0
        }
    }

    func position(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        let elapsed = isPlaying ? max(0, time - sampledAt) : 0
        let adjustment = isPlaying ? clockCorrection * max(0, 1 - elapsed) : 0
        return min(max(0, position + elapsed * rate + adjustment), duration)
    }
}

struct PlayerState: Sendable {
    var track: PlaybackSnapshot?
    var unavailable = false
}

enum AutomationAccess: Sendable, Equatable {
    case allowed, denied, undecided, notRunning, unavailable

    init(status: OSStatus) {
        switch status {
        case noErr: self = .allowed
        case OSStatus(errAEEventNotPermitted): self = .denied
        case OSStatus(errAEEventWouldRequireUserConsent): self = .undecided
        case OSStatus(procNotFound): self = .notRunning
        default: self = .unavailable
        }
    }

    static func check(_ player: Player) async -> Self {
        guard Player.automationTargets.contains(player) else { return .unavailable }
        return await Task.detached(priority: .utility) {
            Self(status: AppleEvents(player).permission(prompt: false))
        }.value
    }
}

/// All Apple events run off the UI thread, including the first-use consent request.
final class PlayerAutomation: Sendable {
    private let queue = DispatchQueue(label: "dev.notch.player-automation", qos: .utility)

    // A consent dialog can stay open indefinitely. Keep the playback queue free.
    func requestAccessIfNeeded(_ player: Player) async -> Bool {
        guard Player.automationTargets.contains(player) else { return false }
        return await Task.detached(priority: .utility) {
            let events = AppleEvents(player)
            guard AutomationAccess(status: events.permission(prompt: false)) == .undecided else { return false }
            return events.permission(prompt: true) == noErr
        }.value
    }

    enum LocalState: Equatable, Sendable {
        case needsConsent, unavailable, activeTab(String), favorite(Bool)
        case settings(shuffle: Bool?, repeatMode: RepeatMode?, favorite: Bool?, localALAC: Bool)
    }

    func localState(for track: PlaybackSnapshot, setFavorite: Bool? = nil) async -> LocalState {
        guard !track.suppressPlayerSettings else { return .unavailable }
        guard Player.allCases.contains(track.player) || track.player.activeTabCode != nil else { return .unavailable }
        return await run {
            let events = AppleEvents(track.player)
            switch events.permission(prompt: false) {
            case OSStatus(errAEEventWouldRequireUserConsent): return .needsConsent
            case OSStatus(errAEEventNotPermitted) where Player.allCases.contains(track.player):
                return .needsConsent
            case OSStatus(noErr): break
            default: return .unavailable
            }
            if let code = track.player.activeTabCode {
                return .activeTab(events.frontTabTitle(code) ?? "")
            }
            if track.player == .spotify, events.spotifyAd {
                return .settings(shuffle: nil, repeatMode: nil, favorite: nil, localALAC: false)
            }
            let item = events.musicItem(matching: track)
            let favorite = item.flatMap { events.favorite(for: $0, setTo: setFavorite) }
            if setFavorite != nil { return favorite.map(LocalState.favorite) ?? .unavailable }
            let alac = !track.features.lossless && !track.features.radio && item.map(events.isLocalALAC) == true
            return .settings(shuffle: events.shuffle, repeatMode: events.availableRepeatMode,
                             favorite: favorite, localALAC: alac)
        }
    }

    // Keep the fallback player stable across desktop switches.
    static func fallbackPlayer(playing: [Player], paused: [Player], current: Player?, frontmost: Player?) -> Player? {
        let candidates = playing.isEmpty ? paused : playing
        if let current, candidates.contains(current) { return current }
        if let frontmost, candidates.contains(frontmost) { return frontmost }
        return candidates.first
    }

    func read(
        running: [Player], current: Player?, frontmost: Player?, artworkFor trackID: String?
    ) async -> PlayerState {
        await run {
            var result = PlayerState()
            let available = running.compactMap { player -> (AppleEvents, OSType)? in
                let events = AppleEvents(player)
                let permission = events.permission(prompt: false)
                guard permission == noErr else {
                    if permission != errAEEventNotPermitted && permission != errAEEventWouldRequireUserConsent {
                        result.unavailable = true
                    }
                    return nil
                }
                guard let state = events.read("pPlS")?.enumCodeValue else {
                    result.unavailable = true
                    return nil
                }
                return (events, state)
            }
            let playing = available.filter { $0.1 == fourCC("kPSP") }
            let paused = available.filter { $0.1 == fourCC("kPSp") }
            let selected = Self.fallbackPlayer(playing: playing.map { $0.0.player },
                                               paused: paused.map { $0.0.player },
                                               current: current, frontmost: frontmost)
            if let selection = available.first(where: { $0.0.player == selected }) {
                result.track = selection.0.snapshot(isPlaying: !playing.isEmpty, artworkFor: trackID)
                if result.track == nil { result.unavailable = true }
            }
            return result
        }
    }

    func perform(_ command: PlaybackCommand, player: Player) async -> Bool {
        guard Player.allCases.contains(player) else { return false }
        let sent = await run {
            let events = AppleEvents(player)
            guard events.permission(prompt: false) == noErr else { return false }
            switch command {
            case .previous: return events.send(player.eventClass, fourCC("Prev")) != nil
            case .playing(let play): return events.send(player.eventClass, fourCC(play ? "Play" : "Paus")) != nil
            case .next: return events.send(player.eventClass, fourCC("Next")) != nil
            case .seek(let seconds): return events.set("pPos", to: .init(double: seconds))
            case .repeatMode(let desired):
                guard !events.spotifyAd, let current = events.availableRepeatMode else { return false }
                return current == desired || events.setRepeatMode(desired)
            case .shuffle(let enabled):
                guard !events.spotifyAd, let current = events.shuffle else { return false }
                return current == enabled || events.set(events.shuffleCode, to: .init(boolean: enabled))
            }
        }
        guard sent else { return false }
        let matches: @Sendable (AppleEvents) -> Bool
        switch command {
        case .shuffle(let enabled): matches = { $0.shuffle == enabled }
        case .repeatMode(let mode): matches = { $0.repeatMode == mode }
        default: return true
        }
        // A successful Apple event only acknowledges delivery. Read back the
        // player property, allowing for an asynchronous Spotify Connect update.
        for delay in [0, 100, 250] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled else { return false }
            if await run({ matches(AppleEvents(player)) }) { return true }
        }
        return false
    }

    private func run<Value: Sendable>(_ operation: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: operation()) }
        }
    }
}

private struct AppleEvents {
    let player: Player
    let target: NSAppleEventDescriptor

    init(_ player: Player) {
        self.player = player
        target = NSAppleEventDescriptor(bundleIdentifier: player.rawValue)
    }

    var shuffleCode: String { player == .music ? "pShE" : "pShu" }

    var spotifyAd: Bool {
        player == .spotify && read("ID  ", of: property("pTrk"))?.stringValue?.hasPrefix("spotify:ad:") == true
    }

    var shuffle: Bool? {
        read(shuffleCode)?.coerce(toDescriptorType: typeBoolean)?.booleanValue
    }

    // Spotify shares pReE across both capabilities. Verify writes against pRep
    // and allow an active setting to be turned off even if pReE changes.
    var availableRepeatMode: RepeatMode? {
        let mode = repeatMode
        if player == .spotify, mode == .off,
           read("pReE")?.coerce(toDescriptorType: typeBoolean)?.booleanValue != true { return nil }
        return mode
    }

    var repeatMode: RepeatMode? {
        if player == .spotify {
            return read("pRep")?.coerce(toDescriptorType: typeBoolean).map { $0.booleanValue ? .all : .off }
        }
        guard player == .music, let code = read("pRpt")?.enumCodeValue else { return nil }
        return RepeatMode(musicCode: code)
    }

    func setRepeatMode(_ mode: RepeatMode) -> Bool {
        if player == .spotify {
            return mode != .one && set("pRep", to: .init(boolean: mode == .all))
        }
        return player == .music && set("pRpt", to: .init(enumCode: mode.musicCode))
    }

    func permission(prompt: Bool) -> OSStatus {
        guard let address = target.aeDesc else { return OSStatus(errAEEventNotPermitted) }
        return AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, prompt)
    }

    func snapshot(isPlaying: Bool, artworkFor previousTrackID: String?) -> PlaybackSnapshot? {
        let currentTrack = property("pTrk")
        let track: NSAppleEventDescriptor
        if let reference = read("pTrk"), reference.descriptorType == typeObjectSpecifier {
            track = reference
        } else {
            track = currentTrack
        }
        guard let title = read("pnam", of: track)?.stringValue, !title.isEmpty else { return nil }
        let artist = read("pArt", of: track)?.stringValue ?? ""
        let id = read(player == .music ? "pPIS" : "ID  ", of: track)?.stringValue
        let trackID = "\(player.rawValue):\(id ?? "\(artist)/\(title)")"
        let rawDuration = read("pDur", of: track)?.doubleValue ?? 0
        // Spotify reports milliseconds in the desktop app. Music reports seconds.
        let seconds = player == .spotify ? rawDuration / 1_000 : rawDuration
        let position = read("pPos")?.doubleValue ?? 0
        var snapshot = PlaybackSnapshot(
            player: player, trackID: trackID, title: title, artist: artist,
            duration: seconds.isFinite ? max(0, seconds) : 0,
            position: position.isFinite ? max(0, position) : 0,
            isPlaying: isPlaying, shuffle: shuffle, repeatMode: availableRepeatMode
        )
        if player == .spotify { snapshot.features.applySpotifyRestrictions(identifier: id) }
        // The scripting dictionary has no reliable live flag. A stream title
        // without a timeline identifies a radio stream, not necessarily live.
        if player == .music, seconds <= 0, let stream = read("pStT")?.stringValue, !stream.isEmpty {
            snapshot.features.radio = true
            snapshot.features.seek = false
            snapshot.features.previous = nil
            snapshot.features.next = nil
        }
        if player == .music, trackID != previousTrackID {
            let firstArtwork = object(want: fourCC("cArt"), form: OSType(formAbsolutePosition),
                                      selection: .init(int32: 1), container: track)
            let data = read("pRaw", of: firstArtwork)?.data
            if let data, !data.isEmpty, data.count <= 12 * 1_024 * 1_024 {
                snapshot.artwork = data
            }
        }
        return snapshot
    }

    func read(_ code: String, of container: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor? {
        send(kAECoreSuite, kAEGetData, object: property(code, of: container))?
            .paramDescriptor(forKeyword: keyDirectObject)
    }

    func frontTabTitle(_ code: String) -> String? {
        let window = object(want: fourCC("cwin"), form: OSType(formAbsolutePosition),
                            selection: .init(int32: 1), container: .null())
        return read("pnam", of: property(code, of: window))?.stringValue
    }

    // Bind reads and writes to the same concrete item, never to the moving "current track".
    func musicItem(matching expected: PlaybackSnapshot) -> NSAppleEventDescriptor? {
        guard player == .music, let item = read("pTrk"), item.descriptorType == typeObjectSpecifier,
              read("pnam", of: item)?.stringValue == expected.title,
              (read("pArt", of: item)?.stringValue ?? "") == expected.artist else { return nil }
        return item
    }

    // Music can identify local ALAC files when MediaRemote omits the codec.
    func isLocalALAC(_ item: NSAppleEventDescriptor) -> Bool {
        guard read("pcls", of: item)?.typeCodeValue == fourCC("cFlT"),
              let kind = read("pKnd", of: item)?.stringValue else { return false }
        return kind.localizedCaseInsensitiveContains("Apple Lossless")
    }

    func favorite(for item: NSAppleEventDescriptor, setTo desired: Bool?) -> Bool? {
        guard let value = read("pLov", of: item)?.coerce(toDescriptorType: typeBoolean) else { return nil }
        guard let desired, desired != value.booleanValue else { return value.booleanValue }
        guard read("pTrk")?.data == item.data,
              set("pLov", to: .init(boolean: desired), of: item) else { return nil }
        return read("pLov", of: item)?.booleanValue
    }

    func set(_ code: String, to value: NSAppleEventDescriptor, of item: NSAppleEventDescriptor = .null()) -> Bool {
        send(kAECoreSuite, kAESetData, object: property(code, of: item), value: value) != nil
    }

    func send(
        _ eventClass: OSType, _ id: OSType,
        object: NSAppleEventDescriptor? = nil, value: NSAppleEventDescriptor? = nil
    ) -> NSAppleEventDescriptor? {
        let event = NSAppleEventDescriptor(
            eventClass: eventClass, eventID: id, targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        if let object { event.setParam(object, forKeyword: keyDirectObject) }
        if let value { event.setParam(value, forKeyword: keyAEData) }
        guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 1.5),
              reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0 == 0 else { return nil }
        return reply
    }

    private func property(_ code: String, of container: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor {
        object(want: typeProperty, form: OSType(formPropertyID), selection: .init(typeCode: fourCC(code)), container: container)
    }

    private func object(
        want: OSType, form: OSType, selection: NSAppleEventDescriptor,
        container: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(.init(typeCode: want), forKeyword: OSType(keyAEDesiredClass))
        record.setDescriptor(.init(enumCode: form), forKeyword: OSType(keyAEKeyForm))
        record.setDescriptor(selection, forKeyword: OSType(keyAEKeyData))
        record.setDescriptor(container, forKeyword: OSType(keyAEContainer))
        return record.coerce(toDescriptorType: typeObjectSpecifier) ?? record
    }
}

extension RepeatMode {
    var musicCode: OSType {
        switch self {
        case .off: fourCC("kRpO")
        case .all: fourCC("kAll")
        case .one: fourCC("kRp1")
        }
    }

    init?(musicCode: OSType) {
        switch musicCode {
        case Self.off.musicCode: self = .off
        case Self.all.musicCode: self = .all
        case Self.one.musicCode: self = .one
        default: return nil
        }
    }
}

private func fourCC(_ code: String) -> OSType {
    precondition(code.utf8.count == 4)
    return code.utf8.reduce(0) { ($0 << 8) | OSType($1) }
}
