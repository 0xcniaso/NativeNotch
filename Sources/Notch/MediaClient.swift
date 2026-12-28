import AppKit
import MediaWire

/// One helper process per wake cycle.
@MainActor
final class MediaClient {
    private var process: Process?
    private var commands: FileHandle?
    private var watchdog: Task<Void, Never>?
    private var pending: CheckedContinuation<Bool, Never>?
    private var pendingGeneration: UInt64?
    private(set) var rejectedStaleCommand = false
    private var failed = false
    private(set) var awaitingFirstState = false
    var onState: ((PlaybackSnapshot?) -> Void)?

    func start() {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NotchMediaHelper")
        start(helper: url)
    }

    func start(helper: URL) {
        guard process == nil, !failed else { return }
        let child = Process()
        let input = Pipe(), output = Pipe()
        child.executableURL = helper
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { failed = true; return }
        process = child
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { disable(); return }
        commands = writer
        awaitingFirstState = true
        armTimeout(seconds: 3)

        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer {
                try? reader.close()
                DispatchQueue.main.async { [weak self] in
                    if self?.process === child { self?.disable() }
                }
            }
            var buffer = Data()
            while true {
                // read(upToCount:) can block until a full buffer arrives on a live pipe.
                let chunk = reader.availableData
                guard !chunk.isEmpty else { return }
                var remaining = chunk[...]
                while let end = remaining.firstIndex(of: 10) {
                    buffer.append(remaining[..<end])
                    guard buffer.count <= MediaMessage.frameLimit,
                          let event = try? JSONDecoder().decode(MediaMessage.self, from: buffer) else { return }
                    buffer = Data()
                    remaining = remaining[remaining.index(after: end)...]
                    DispatchQueue.main.async { [weak self] in
                        if self?.process === child { self?.receive(event) }
                    }
                }
                buffer.append(remaining)
                if buffer.count > MediaMessage.frameLimit { return }
            }
        }
    }

    func stop() {
        // An explicit stop ends this wake cycle. A new one can try the helper again.
        failed = false
        awaitingFirstState = false
        watchdog?.cancel()
        watchdog = nil
        let child = process
        process = nil
        try? commands?.close()
        commands = nil
        if let child, child.isRunning { child.terminate() }
        pending?.resume(returning: false)
        pending = nil
        pendingGeneration = nil
    }

    func disable() {
        guard !failed else { return }
        stop()
        failed = true
        onState?(nil)
    }

    // A missed reply might mean a command already ran. Never replay it on another route.
    func perform(_ action: PlaybackCommand, generation: UInt64) async -> Bool {
        rejectedStaleCommand = false
        guard pending == nil, let commands,
              var data = try? JSONEncoder().encode(Request(action, generation: generation)) else { return false }
        data.append(10)
        return await withCheckedContinuation { reply in
            pending = reply
            pendingGeneration = generation
            armTimeout(seconds: 2)
            do { try commands.write(contentsOf: data) } catch { disable() }
        }
    }

    private func armTimeout(seconds: Int) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.disable()
        }
    }

    private func receive(_ event: MediaMessage) {
        switch event {
        case .result(let ok):
            guard let reply = pending else { disable(); return }
            pending = nil
            // A rejection still counts as a reply.
            rejectedStaleCommand = !ok && pendingGeneration == nil
            pendingGeneration = nil
            reply.resume(returning: ok)
        case .state(let state):
            awaitingFirstState = false
            // A skip can invalidate a pending request before its reply arrives.
            if pendingGeneration != state?.generation { pendingGeneration = nil }
            onState?(state.flatMap { PlaybackSnapshot(remote: $0) })
        }
        if pending == nil && process != nil { armTimeout(seconds: 18) }
    }
}

extension PlaybackSnapshot {
    @MainActor init?(remote state: RemoteTrack) {
        guard !state.bundle.isEmpty, !state.title.isEmpty, state.generation > 0,
              state.duration.isFinite, (0...31_536_000).contains(state.duration),
              (0...state.duration).contains(state.elapsed), state.rate == 0 || (0.01...16).contains(state.rate),
              (state.artwork?.count ?? 0) <= MediaMessage.artworkLimit,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: state.bundle).first
        else { return nil }
        let player = Player(rawValue: state.bundle) ?? Player(bundle: state.bundle, name: app.localizedName ?? "Player")
        self.init(player: player, trackID: "remote:\(state.bundle):\(state.generation)",
                  title: state.title, artist: state.artist, duration: state.duration,
                  position: state.elapsed, isPlaying: state.playing, shuffle: state.shuffle,
                  artwork: state.artwork, generation: state.generation, rate: state.rate, features: state.features)
    }
}
