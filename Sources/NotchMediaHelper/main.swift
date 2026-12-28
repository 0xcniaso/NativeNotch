// SPDX-License-Identifier: GPL-3.0-only
// MediaRemote bindings adapted and modified on 2026-12-26. See NOTICE.md and build.sh.
import Foundation
import MediaWire

private typealias ReadInfo = @convention(c) (DispatchQueue, @escaping ([String: Any]?) -> Void) -> Void
private typealias ReadClient = @convention(c) (DispatchQueue, @escaping (AnyObject?) -> Void) -> Void
private typealias ReadPlaying = @convention(c) (DispatchQueue, @escaping (Bool) -> Void) -> Void
private typealias BundleID = @convention(c) (AnyObject?) -> Unmanaged<CFString>?
private typealias Register = @convention(c) (DispatchQueue) -> Void
private typealias Send = @convention(c) (Int, CFDictionary?) -> Bool
private typealias Seek = @convention(c) (Double) -> Void

// Keep the private ABI in the helper process.
@MainActor private func load<T>(_ name: String, as type: T.Type) -> T? {
    guard let handle, let pointer = dlsym(handle, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
}

private let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LOCAL | RTLD_NOW)
private let readInfo = load("MRMediaRemoteGetNowPlayingInfo", as: ReadInfo.self)
private let readClient = load("MRMediaRemoteGetNowPlayingClient", as: ReadClient.self)
private let playing = load("MRMediaRemoteGetNowPlayingApplicationIsPlaying", as: ReadPlaying.self)
private let bundleID = load("MRNowPlayingClientGetBundleIdentifier", as: BundleID.self)
private let parentID = load("MRNowPlayingClientGetParentAppBundleIdentifier", as: BundleID.self)
private let register = load("MRMediaRemoteRegisterForNowPlayingNotifications", as: Register.self)
private let sendCommand = load("MRMediaRemoteSendCommand", as: Send.self)
private let seek = load("MRMediaRemoteSetElapsedTime", as: Seek.self)

private typealias ReadCommands = @convention(c) (DispatchQueue, @escaping (NSArray?) -> Void) -> Void
private typealias CommandCode = @convention(c) (AnyObject) -> Int32
private typealias CommandEnabled = @convention(c) (AnyObject) -> Bool
private let readCommands = load("MRMediaRemoteGetSupportedCommands", as: ReadCommands.self)
private let commandCode = load("MRMediaRemoteCommandInfoGetCommand", as: CommandCode.self)
private let commandEnabled = load("MRMediaRemoteCommandInfoGetEnabled", as: CommandEnabled.self)

private func property(_ key: String, on object: NSObject?) -> NSObject? {
    guard let object, object.responds(to: NSSelectorFromString(key)) else { return nil }
    return object.value(forKey: key) as? NSObject
}

private struct Commands {
    var enabled: Set<Int>?
    var intervals: [Int: Int] = [:]

    @MainActor static func read(_ completion: @escaping @MainActor (Commands) -> Void) {
        guard let readCommands, let commandCode, let commandEnabled else { completion(Commands()); return }
        readCommands(.main) { entries in
            guard let entries, entries.count > 0 else { completion(Commands()); return }
            var result = Commands(enabled: [])
            for case let entry as NSObject in entries where commandEnabled(entry) {
                let code = Int(commandCode(entry))
                result.enabled?.insert(code)
                guard code == 17 || code == 18,
                      let options = property("options", on: entry) as? [String: Any] else { continue }
                let preferred = options["kMRMediaRemoteCommandInfoPreferredIntervalsKey"] as? [NSNumber]
                if let seconds = (options["kMRMediaRemoteCommandInfoSkipInterval"] as? NSNumber) ?? preferred?.first,
                   (1...3600).contains(seconds.doubleValue), seconds.doubleValue == Double(seconds.intValue) {
                    result.intervals[code] = seconds.intValue
                }
            }
            completion(result)
        }
    }

    func transport(_ action: PlaybackCommand, state: RemoteTrack) -> Int? {
        switch action {
        case .playing(let play):
            if !play && state.features.stopInsteadOfPause { return 3 }
            let direct = play ? 0 : 1
            if enabled?.contains(direct) != false { return direct }
            return enabled?.contains(2) == true ? 2 : nil
        case .previous, .next:
            let forward = action == .next
            let codes = forward ? [4, 13, 15, 17] : [5, 12, 14, 18]
            return codes.first { enabled?.contains($0) != false }
        default: return nil
        }
    }
}

private func emit(_ message: MediaMessage) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    guard var data = try? encoder.encode(message), data.count <= MediaMessage.frameLimit else { exit(1) }
    data.append(10)
    do { try FileHandle.standardOutput.write(contentsOf: data) } catch { exit(0) }
}

@MainActor private final class Monitor {
    private var reading = false
    private var commands = Commands()
    private let audioController = (NSClassFromString("MRNowPlayingAudioFormatController") as? NSObject.Type)?.init()

    // The catalog codec can differ from the active stream.
    private func isLossless(source: String) -> Bool {
        guard let info = property("audioFormatContentInfo", on: audioController),
              property("bundleID", on: info) as? String == source,
              let format = property("audioFormat", on: info),
              property("hasCodec", on: format) as? Bool == true,
              let codec = property("codec", on: format) as? NSNumber else { return false }
        return PlaybackFeatures.losslessCodec(codec.uint32Value)
    }

    private var dirty = false
    private var generation: UInt64 = 0
    private var identity: [String] = []
    private var lastArt: Data?
    private var lastClock: (time: TimeInterval, position: Double, rate: Double, duration: Double, playing: Bool)?
    private var pending: Request?
    private var commandRefresh: Task<Void, Never>?
    private var emptySince: TimeInterval?

    func request(_ command: Request) {
        guard pending == nil else { emit(.result(false)); return }
        pending = command
        refresh()
    }

    private func client(_ completion: @escaping @MainActor (String?) -> Void) {
        readClient?(.main) { value in
            guard let value else { completion(nil); return }
            let bundle = parentID?(value) ?? bundleID?(value)
            completion(bundle?.takeUnretainedValue() as String?)
        }
    }

    func refresh() {
        guard !reading else { dirty = true; return }
        reading = true
        let request = pending
        pending = nil
        client { [self] source in
            guard let source, !source.isEmpty else { finish(nil, request); return }
            readInfo?(.main) { [self] info in
                let title = ["Title", "RadioStationName"].compactMap {
                    (info?["kMRMediaRemoteNowPlayingInfo" + $0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }.first { !$0.isEmpty }
                guard let info, let title else {
                    finish(nil, request)
                    return
                }
                playing?(.main) { [self] isPlaying in
                    Commands.read { [self] supported in
                        client { [self] current in
                            guard current == source else {
                                dirty = true
                                finish(nil, request)
                                return
                            }
                            commands = supported
                            let state = snapshot(info, source: source, title: title, playing: isPlaying)
                            finish(state, request)
                        }
                    }
                }
            }
        }
    }

    private func snapshot(_ info: [String: Any], source: String, title: String, playing: Bool) -> RemoteTrack {
        func field(_ key: String) -> Any? { info["kMRMediaRemoteNowPlayingInfo" + key] }
        func number(_ key: String, default fallback: Double = 0) -> Double {
            guard let n = field(key) as? Double, n.isFinite else { return fallback }
            return n
        }
        var state = RemoteTrack()
        state.bundle = source
        state.title = String(title.prefix(1024))
        state.artist = String((field("Artist") as? String ?? "").prefix(1024))
        let stationName = field("RadioStationName") as? String ?? ""
        let station = !stationName.isEmpty || (field("RadioStationStringIdentifier") as? String)?.isEmpty == false ||
            ((field("RadioStationIdentifier") as? NSNumber)?.int64Value ?? 0) > 0
        state.features = PlaybackFeatures(
            liveFlag: field("IsAlwaysLive") as? Bool == true, duration: field("Duration") as? Double,
            station: station, music: source == "com.apple.Music",
            explicit: field("IsExplicitTrack") as? Bool == true, lossless: isLossless(source: source),
            prohibitsSkip: field("ProhibitsSkip") as? Bool == true,
            enabled: commands.enabled, intervals: commands.intervals
        )
        if source == "com.spotify.client" {
            state.features.applySpotifyRestrictions(identifier: field("ContentItemIdentifier") as? String)
        }
        if state.artist.isEmpty && stationName != state.title { state.artist = String(stationName.prefix(1024)) }
        let key = [source, state.title, state.artist, field("Album") as? String ?? "",
                   field("UniqueIdentifier").map { String(describing: $0) } ?? ""]
        let changed = identity != key
        if changed {
            identity = key
            generation &+= 1
            lastArt = nil
        }
        state.generation = generation
        state.playing = playing
        let previous = changed ? nil : lastClock
        state.duration = state.features.live ? 0 : min(max(0, number("Duration", default: previous?.duration ?? 0)), 31_536_000)
        let age = (field("Timestamp") as? Date).map { max(0, -$0.timeIntervalSinceNow) } ?? 0
        let now = ProcessInfo.processInfo.systemUptime
        state.applyClock(speed: number("PlaybackRate", default: 1),
                         position: number("ElapsedTime", default: -1), age: age,
                         previous: previous.map { ($0.position + (now - $0.time) * $0.rate, $0.playing) })
        lastClock = (now, state.elapsed, playing ? state.rate : 0, state.duration, playing)
        if let mode = field("ShuffleMode") as? Int, (1...3).contains(mode) { state.shuffle = mode != 1 }
        if let bytes = field("ArtworkData") as? Data, !bytes.isEmpty,
           bytes.count <= MediaMessage.artworkLimit, bytes != lastArt {
            lastArt = bytes
            state.artwork = bytes
        } else if changed, source == "com.spotify.client", lastArt == nil {
            // Spotify may publish metadata before the cover. Retry once per item
            // if a notification hasn't already delivered it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, expected = generation] in
                guard let self, self.generation == expected, !self.identity.isEmpty,
                      self.lastArt == nil else { return }
                self.refresh()
            }
        }
        return state
    }

    private func finish(_ state: RemoteTrack?, _ request: Request?) {
        defer {
            reading = false
            if dirty {
                dirty = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.refresh() }
            }
        }
        // Debounce empty sessions between apps, except during command checks.
        if state == nil, request == nil, !identity.isEmpty {
            let now = ProcessInfo.processInfo.systemUptime
            if emptySince == nil {
                emptySince = now
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                    guard let self, self.emptySince == now else { return }
                    self.refresh()
                }
                return
            }
            if let emptySince, now - emptySince < 0.18 { return }
        }
        emptySince = nil
        if state == nil {
            if !identity.isEmpty { identity = []; lastArt = nil }
        }
        emit(.state(state))
        guard let request else { return }
        // Never send a global transport command after a client or item switch.
        guard let state, state.generation == request.generation else { emit(.result(false)); return }
        guard state.features.allows(request.action) else { emit(.result(false)); return }
        let accepted: Bool
        switch request.action {
        case .playing, .next, .previous:
            guard let code = commands.transport(request.action, state: state) else { emit(.result(false)); return }
            // Only a relative toggle needs a state check. Direct commands must
            // still reach the player when its metadata lags a rapid second click.
            if code == 2, case .playing(let desired) = request.action, desired == state.playing {
                accepted = true
            } else {
                accepted = sendCommand?(code, nil) == true
            }
        case .seek(let value):
            guard let seek, state.duration > 0, value.isFinite else { emit(.result(false)); return }
            seek(min(max(value, 0), state.duration))
            accepted = true
        case .repeatMode:
            // Only targeted Apple events can verify this setting for the supported players.
            accepted = false
        case .shuffle(let desired):
            guard let current = state.shuffle else { emit(.result(false)); return }
            accepted = current == desired || sendCommand?(6, nil) == true
        }
        emit(.result(accepted))
        if accepted {
            commandRefresh?.cancel()
            let sentAt = ProcessInfo.processInfo.systemUptime
            commandRefresh = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.refresh()
                // Recheck the clock once if the player sends no further notification.
                guard case .seek(let target) = request.action else { return }
                try? await Task.sleep(for: .milliseconds(750))
                guard !Task.isCancelled, let self, self.generation == request.generation,
                      !self.identity.isEmpty, let clock = self.lastClock else { return }
                let expected = min(clock.duration, target + max(0, clock.time - sentAt) * clock.rate)
                if clock.time < sentAt || abs(clock.position - expected) > 0.4 { self.refresh() }
            }
        }
    }
}

guard readInfo != nil, readClient != nil, playing != nil, bundleID != nil, register != nil,
      sendCommand != nil, seek != nil else { exit(1) }
private let monitor = Monitor()
register?(.main)
for name in ["kMRMediaRemoteSupportedCommandsDidChangeNotification",
             "kMRMediaRemoteAudioFormatContentInfoDidChange",
             "kMRMediaRemoteNowPlayingInfoDidChangeNotification",
             "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
             "kMRMediaRemoteNowPlayingApplicationDidChangeNotification"] {
    NotificationCenter.default.addObserver(forName: .init(name), object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { monitor.refresh() }
    }
}
DispatchQueue.global(qos: .utility).async {
    while let line = readLine() {
        guard line.utf8.count < 1024, let request = try? JSONDecoder().decode(Request.self, from: Data(line.utf8)) else { exit(1) }
        DispatchQueue.main.async { monitor.request(request) }
    }
    exit(0) // The app closed its pipe or quit.
}
Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { _ in
    MainActor.assumeIsolated { monitor.refresh() }
}
monitor.refresh()
RunLoop.main.run()
