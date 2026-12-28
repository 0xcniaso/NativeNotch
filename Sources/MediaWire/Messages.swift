import Foundation

// Messages exchanged over the helper’s stdin and stdout.
package enum RepeatMode: String, Codable, Sendable {
    case off, all, one
}

package enum PlaybackCommand: Codable, Sendable, Equatable {
    case previous, playing(Bool), next, seek(Double), shuffle(Bool), repeatMode(RepeatMode)
}

package struct Request: Codable, Sendable {
    package let generation: UInt64
    package let action: PlaybackCommand

    package init(_ action: PlaybackCommand, generation: UInt64) {
        self.generation = generation
        self.action = action
    }
}

package struct RemoteTrack: Codable, Sendable {
    package var generation: UInt64 = 0
    package var bundle = ""
    package var title = ""
    package var artist = ""
    package var playing = false
    package var duration = 0.0
    package var elapsed = 0.0
    package var rate = 1.0
    package var features = PlaybackFeatures()
    package var shuffle: Bool?
    package var artwork: Data?
    package init() {}

    // Spotify can report "playing" before its clock starts. Keep transport
    // controls responsive while the first frame is still at zero.
    package mutating func applyClock(speed: Double, position: Double, age: Double,
                                     previous: (position: Double, playing: Bool)?) {
        let atStart = position == 0 || (position < 0 && (previous?.position ?? 0) == 0)
        if bundle == "com.spotify.client", playing, speed == 0, atStart {
            elapsed = 0
            rate = 0
            return
        }
        rate = (0.01...16).contains(speed) ? speed : 1
        var estimate = position >= 0 ? position + (playing && speed > 0 ? age * rate : 0) : 0
        if let previous, position < 0 || (playing && speed == 0) ||
            (playing != previous.playing && age > 0.4 && speed > 0) {
            estimate = previous.position
        }
        elapsed = min(duration, max(0, estimate))
    }
}

package enum MediaMessage: Codable, Sendable {
    case state(RemoteTrack?)
    case result(Bool)

    package static let artworkLimit = 12 * 1024 * 1024
    package static let frameLimit = 18 * 1024 * 1024
}

package struct PlaybackFeatures: Codable, Equatable, Sendable {
    package enum Navigation: Codable, Equatable, Sendable {
        case track, seconds(Int), skip

        package var interval: Int? {
            guard case .seconds(let seconds) = self else { return nil }
            return seconds
        }
    }
    package var live = false
    package var radio = false
    package var explicit = false
    package var lossless = false
    package var seek = true
    package var play = true
    package var pause = true
    package var stopInsteadOfPause = false
    package var queueRestricted = false
    package var previous: Navigation? = .track
    package var next: Navigation? = .track

    package init() {}

    package init(liveFlag: Bool, duration: Double?, station: Bool, music: Bool,
                 explicit: Bool, lossless: Bool, prohibitsSkip: Bool,
                 enabled: Set<Int>?, intervals: [Int: Int] = [:]) {
        // Chrome reports infinity for live video. A missing duration can mean loading.
        live = liveFlag || duration == .infinity
        radio = station || (music && live)
        self.explicit = explicit
        self.lossless = lossless
        seek = !live && (enabled?.contains(24) ?? !radio)
        let broadcast = music && live
        let toggle = enabled?.contains(2) == true
        play = (enabled?.contains(0) ?? true) || toggle
        stopInsteadOfPause = enabled?.contains(3) == true &&
            (broadcast || (enabled?.contains(1) == false && !toggle))
        pause = stopInsteadOfPause || (enabled?.contains(1) ?? true) || toggle
        func navigation(_ forward: Bool) -> Navigation? {
            guard !broadcast, !prohibitsSkip else { return nil }
            guard let enabled else { return live || radio ? nil : .track }
            if enabled.contains(forward ? 4 : 5) { return .track }
            guard !live else { return nil }
            if enabled.contains(forward ? 13 : 12) { return .seconds(15) }
            if enabled.contains(forward ? 15 : 14) { return .seconds(30) }
            let skip = forward ? 17 : 18
            guard enabled.contains(skip) else { return nil }
            return intervals[skip].map(Navigation.seconds) ?? .skip
        }
        previous = navigation(false)
        next = navigation(true)
    }

    package static func losslessCodec(_ codec: UInt32) -> Bool {
        codec == 0x616C6163 || codec == 0x666C6163 // Core Audio ALAC and FLAC
    }

    // Spotify can still report global queue settings during an ad.
    package mutating func applySpotifyRestrictions(identifier: String?) {
        if identifier?.hasPrefix("spotify:ad:") == true {
            previous = nil
            next = nil
            seek = false
        }
        queueRestricted = previous == nil && next == nil
    }

    package func allows(_ command: PlaybackCommand) -> Bool {
        switch command {
        case .previous: previous != nil
        case .next: next != nil
        case .playing(let desired): desired ? play : pause
        case .seek: seek && !live
        case .shuffle, .repeatMode: !live && !radio && !queueRestricted
        }
    }
}
