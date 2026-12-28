// SPDX-License-Identifier: GPL-3.0-only
// Adapted and modified on 2026-12-26. See NOTICE.md for attribution and changes.

import SwiftUI
import MediaWire

struct PlayerView: View {
    let playback: Playback
    @Environment(\.colorSchemeContrast) private var contrast
    // Keep the transport centered even when the source has no action at one end.
    private var emptyControl: some View {
        Color.clear.frame(maxWidth: .infinity).frame(height: 44)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func playbackButton(_ track: PlaybackSnapshot?) -> some View {
        let playing = track?.isPlaying == true
        let stop = track?.features.stopInsteadOfPause == true
        return ControlButton(symbol: playing ? (stop ? "stop.fill" : "pause.fill") : "play.fill",
                             label: playing ? (stop ? "Stop" : "Pause") : "Play",
                             role: stop ? .broadcast : .playback,
                             enabled: track?.features.allows(.playing(!playing)) == true) {
            playback.press(.playback)
        }
    }

    @ViewBuilder private func navigation(_ action: PlaybackFeatures.Navigation?, forward: Bool) -> some View {
        let command = forward ? PlaybackCommand.next : .previous
        switch action {
        case .track, nil:
            // Browsers can publish navigation commands after the title.
            if let track = playback.track, action != nil || track.showsLive || track.player.activeTabCode != nil {
                ControlButton(symbol: forward ? "forward.fill" : "backward.fill",
                              label: forward ? "Next Track" : "Previous Track",
                              role: forward ? .next : .previous,
                              enabled: action != nil) { playback.perform(command) }
            } else {
                emptyControl
            }
        case .seconds, .skip:
            let base = forward ? "goforward" : "gobackward"
            let seconds = action?.interval
            let candidate = seconds.map { base + "." + String($0) } ?? base
            let symbol = NSImage(systemSymbolName: candidate, accessibilityDescription: nil) == nil ? base : candidate
            let label = (forward ? "Skip Forward" : "Skip Back") + (seconds.map { " \($0) Seconds" } ?? "")
            ControlButton(symbol: symbol, label: label, role: .jump) { playback.perform(command) }
        }
    }

    var body: some View {
        let track = playback.track
        let label = playback.trackLabel
        let scale = playback.textScale
        let musicLive = track?.musicLive == true
        let live = track?.showsLive == true
        let emptyTitle = playback.unavailable ? "Player unavailable" : "Nothing playing"
        let secondary = Color.white.opacity(contrast == .increased ? 1 : 0.62)

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: scale) {
                HStack(spacing: 5 * scale) {
                    MarqueeText(text: label?.title ?? emptyTitle,
                                font: .system(size: 16 * scale, weight: .semibold),
                                fitToText: label?.explicit == true)
                        .foregroundStyle(.white)
                    if label?.explicit == true {
                        Image(systemName: "e.square.fill")
                            .font(.system(size: 12 * scale, weight: .medium))
                            .foregroundStyle(live ? .white : secondary)
                            .fixedSize()
                            .accessibilityLabel("Explicit")
                            .help("Explicit")
                    }
                }
                .frame(height: 20 * scale)
                if !musicLive || label?.artist.isEmpty == false {
                    let placeholder = playback.unavailable ? "Check Music or Spotify" : "Play a song in Music or Spotify"
                    MarqueeText(text: label?.artist ?? placeholder, font: .system(size: 15.5 * scale))
                        .foregroundStyle(live && contrast != .increased ? .white.opacity(0.55) : secondary)
                        .frame(height: 20 * scale)
                }
                if label?.lossless == true {
                    HStack(spacing: 5 * scale) {
                        LosslessMark()
                            .stroke(style: StrokeStyle(lineWidth: 1.1 * scale, lineCap: .round))
                            .frame(width: 16 * scale, height: 10 * scale)
                            .accessibilityHidden(true)
                        Text("Lossless")
                            .font(.system(size: 12 * scale, weight: .medium))
                    }
                    .foregroundStyle(secondary)
                    .frame(height: 16 * scale)
                }
            }
            .id(label?.id)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: playback.headerHeight)
            .padding(.trailing, track != nil ? 42 : 0)
            .padding(.top, playback.headerTop)
            .padding(.leading, playback.headerInset + playback.coverSize + 17)
            .padding(.trailing, playback.headerInset)

            ProgressRow(playback: playback)
                .id(track?.trackID)
                .padding(.horizontal, playback.headerInset)
                .padding(.top, 8)

            HStack(spacing: 0) {
                if track?.player == .music {
                    if let favorite = playback.favorite, label?.id == track?.trackID {
                        ControlButton(symbol: favorite ? "star.fill" : "star",
                                      label: favorite ? "Remove from Favorites" : "Add to Favorites",
                                      role: .utility, selected: favorite, action: playback.toggleFavorite)
                    } else {
                        emptyControl
                    }
                } else if let track, track.features.allows(.shuffle(true)), let shuffle = track.shuffle {
                    ControlButton(symbol: "shuffle", label: "Shuffle", role: .utility, selected: shuffle) {
                        playback.press(.shuffle)
                    }
                    .accessibilityValue(shuffle ? "On" : "Off")
                } else {
                    emptyControl
                }

                navigation(track?.features.previous, forward: false)
                playbackButton(track)
                navigation(track?.features.next, forward: true)
                if !playback.repeatUnavailable, let mode = track?.repeatMode, let next = track?.nextRepeatMode {
                    let activeValue = track?.player == .spotify ? "On" : "All"
                    ControlButton(symbol: mode == .one ? "repeat.1" : "repeat",
                                  label: "Repeat", role: .utility, selected: mode != .off) {
                        playback.press(.repeatMode)
                    }
                    .accessibilityValue(mode == .one ? "One" : mode == .all ? activeValue : "Off")
                    .help(next == .one ? "Repeat One" : next == .all ? "Turn Repeat On" : "Turn Repeat Off")
                } else {
                    emptyControl
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 5)
            Spacer(minLength: 0)
        }
        .background(Color.clear.contentShape(Rectangle()).onTapGesture { playback.collapse() })
    }
}

private struct LosslessMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 0..<4 {
            let x = rect.width * CGFloat(i) * 0.125
            path.move(to: CGPoint(x: x, y: rect.height * 0.55))
            path.addCurve(to: CGPoint(x: x + rect.width * 0.625, y: rect.height * 0.45),
                          control1: CGPoint(x: x + rect.width * 0.22, y: -rect.height),
                          control2: CGPoint(x: x + rect.width * 0.405, y: 2 * rect.height))
        }
        return path
    }
}

/// Rearm the haptic only after the pointer leaves the end zone.
struct SeekBoundary {
    static func fraction(x: CGFloat, width: CGFloat) -> Double {
        guard width > 10 else { return 0 }
        if x <= 5 { return 0 }
        if x >= width - 5 { return 1 }
        return x / width
    }
    private var armed = false
    mutating func moved(to x: CGFloat, width: CGFloat) -> Bool {
        guard width > 24 else { return false }
        if x >= 12 && x <= width - 12 { armed = true }
        guard armed, x <= 5 || x >= width - 5 else { return false }
        armed = false
        return true
    }
}

/// A fractional path avoids snapping the moving edge to whole layout pixels.
private struct PlaybackBar: View {
    let fraction: Double
    let active: Bool
    let dragging: Bool
    let highContrast: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            Color.white.opacity(highContrast ? 0.40 : 0.36)
            PlayedPortion(fraction: fraction)
                .fill(.white.opacity(highContrast || dragging ? 1 : (active ? 0.80 : 0.57)))
                .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: dragging)
        }
        .clipShape(Capsule())
        .frame(height: dragging ? 12 : (active ? 8 : 7))
        .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: active)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: dragging)
    }

    private struct PlayedPortion: Shape {
        let fraction: Double

        func path(in rect: CGRect) -> Path {
            Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width * fraction, height: rect.height))
        }
    }
}

private struct ProgressRow: View {
    let playback: Playback
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var draft: Double?
    @State private var hovering = false
    @State private var boundary = SeekBoundary()
    @FocusState private var focused: Bool

    private var liveRule: some View {
        Capsule()
            .fill(.white.opacity(contrast == .increased ? 0.55 : 0.145))
            .frame(height: 7)
            .mask {
                LinearGradient(stops: [.init(color: .white, location: 0.86),
                                       .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .accessibilityHidden(true)
    }

    var body: some View {
        let track = playback.track
        let duration = track?.duration ?? 0
        let height = 28 + 14 * (playback.textScale - 1)
        if track?.showsLive == true {
            HStack(spacing: 0) {
                liveRule
                Text("LIVE")
                    .font(.system(size: 10.5 * playback.textScale, weight: .medium))
                    .foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.55))
                    .fixedSize()
                    .padding(.horizontal, 1)
                liveRule.scaleEffect(x: -1, y: 1)
            }
            .frame(height: height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Live broadcast")
        } else if let track, duration > 0 {
            let override = draft
            let total = Int(duration.rounded())
            let totalText = format(total)
            // Both labels and the fill must sample the same frame at pause/resume.
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !track.isPlaying || track.rate == 0 || override != nil)) { _ in
                let current = min(duration, max(0, override ?? track.position()))
                let elapsed = current >= duration ? total : min(Int(current), total)
                let elapsedText = format(elapsed)
                // Equal label widths keep the seek target fixed across minute boundaries.
                let reserve = "−" + totalText
                HStack(spacing: 8) {
                    timestamp(elapsedText, reserve: reserve)
                    GeometryReader { geo in
                        let active = track.features.seek && (hovering || focused)
                        let width = geo.size.width
                        PlaybackBar(fraction: current / duration, active: active,
                                    dragging: draft != nil, highContrast: contrast == .increased)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onHover { hovering = $0 }
                        .help("Playback Position · " + elapsedText + " of " + totalText)
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if focused { focused = false }
                                playback.scrubbing = true
                                if boundary.moved(to: value.location.x, width: width) {
                                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                                }
                                draft = SeekBoundary.fraction(x: value.location.x, width: width) * duration
                            }
                            .onEnded { _ in
                                if let draft { playback.perform(.seek(draft)) }
                                boundary = SeekBoundary()
                                draft = nil
                                playback.scrubbing = false
                            })
                    }
                    .allowsHitTesting(track.features.seek)
                    timestamp("−" + format(total - elapsed), reserve: reserve)
                }
                .font(.system(size: 11 * playback.textScale, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(contrast == .increased || draft != nil ? 1 : 0.64))
                .animation(playback.reduceMotion ? nil : .smooth(duration: 0.18), value: draft != nil)
                .frame(height: height)
                // Keep keyboard focus on a separate target behind the pointer gesture.
                .background {
                    Color.clear
                        .focusable(track.features.seek)
                        .focused($focused)
                        .onKeyPress(.leftArrow) { playback.stepPosition(forward: false); return .handled }
                        .onKeyPress(.rightArrow) { playback.stepPosition(forward: true); return .handled }
                        .allowsHitTesting(false)
                }
                .accessibilityRepresentation {
                    if track.features.seek {
                        Slider(value: Binding(get: { current }, set: { playback.perform(.seek($0)) }),
                               in: 0...duration) { Text("Playback Position") }
                            .accessibilityValue("\(elapsedText) of \(totalText)")
                            .accessibilityAdjustableAction { direction in
                                switch direction {
                                case .increment: playback.stepPosition(forward: true)
                                case .decrement: playback.stepPosition(forward: false)
                                @unknown default: break
                                }
                            }
                    } else {
                        Text("Playback Position").accessibilityValue("\(elapsedText) of \(totalText)")
                    }
                }
                .onChange(of: track.features.seek) {
                    draft = nil
                    boundary = SeekBoundary()
                    playback.scrubbing = false
                }
                .onDisappear { playback.scrubbing = false }
            }
        } else {
            Color.clear.frame(height: height).accessibilityHidden(true)
        }
    }

    private func timestamp(_ value: String, reserve: String) -> some View {
        Text(reserve).hidden()
            .overlay(alignment: .trailing) { Text(value).lineLimit(1) }
            .fixedSize()
    }

    private func format(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

extension View {
    // When Tab focuses the styled control, consume activation here before
    // the panel's unclaimed Space shortcut can toggle playback.
    func playerButtonKeys(enabled: Bool, action: @escaping () -> Void) -> some View {
        focusable(enabled)
            .onKeyPress(keys: [.space, .return], phases: [.down, .repeat]) { key in
                guard enabled, key.modifiers.intersection([.command, .control, .option, .shift]).isEmpty
                else { return .ignored }
                if key.phase == .down { action() }
                return .handled
            }
    }
}

private struct ControlButton: View {
    enum Role {
        case utility, previous, next, playback, broadcast, jump

        var highlightDiameter: CGFloat {
            switch self {
            case .playback, .broadcast: 60
            case .previous, .next, .jump: 48
            case .utility: 44
            }
        }

        var font: Font {
            switch self {
            case .utility: .system(size: 18, weight: .medium)
            case .previous, .next, .jump: .system(size: 24, weight: .medium)
            case .playback, .broadcast: .system(size: 35, weight: .medium)
            }
        }
    }

    let symbol: String
    let label: String
    let role: Role
    var enabled = true
    var selected = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var skipTrigger = false

    private var tint: Color {
        if !enabled {
            if role == .previous || role == .next {
                return .white.opacity(contrast == .increased ? 0.7 : 0.27)
            }
            return contrast == .increased ? .white.opacity(0.7) :
                Color(.sRGB, red: 153/255, green: 151/255, blue: 151/255)
        }
        if role == .utility && selected {
            return Color(.sRGB, red: 113/255, green: 181/255, blue: 254/255)
        }
        if role == .utility && contrast != .increased {
            return Color(.sRGB, red: 128/255, green: 126/255, blue: 126/255)
        }
        return .white
    }

    private func activate() {
        if !reduceMotion && (role == .previous || role == .next) { skipTrigger.toggle() }
        action()
    }

    var body: some View {
        Button(action: activate) {
            Group {
                if role == .playback {
                    PlaybackSymbol(animatableData: symbol == "pause.fill" ? 1 : -1)
                        .animation(reduceMotion ? nil : .interpolatingSpring(
                            mass: 1, stiffness: 171, damping: 18.3, initialVelocity: 6.1
                        ), value: symbol)
                } else if role == .previous || role == .next {
                    SkipSymbol(symbol: symbol, forward: role == .next, trigger: skipTrigger)
                } else {
                    Image(systemName: symbol)
                        .contentTransition(reduceMotion ? .identity :
                            .symbolEffect(.replace.magic(fallback: .downUp), options: .speed(2.5)))
                        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: symbol)
                }
            }
            .symbolRenderingMode(.monochrome)
            .font(role.font)
            .foregroundStyle(tint)
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: selected)
            .frame(width: 44, height: 44)
            .overlay(alignment: .bottom) {
                if selected && differentiate {
                    Circle().fill(.white).frame(width: 4, height: 4).padding(.bottom, 3)
                }
            }
        }
        .buttonStyle(TransportStyle(diameter: role.highlightDiameter))
        .playerButtonKeys(enabled: enabled, action: activate)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected && role == .utility ? .isSelected : [])
        .help(label)
    }
}

private struct TransportStyle: ButtonStyle {
    let diameter: CGFloat
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let feedback: Animation = .easeInOut(duration: pressed ? 0.27 : 0.24)
        configuration.label
            .scaleEffect(pressed && !reduceMotion ? 0.92 : 1)
            .opacity(pressed && reduceMotion ? 0.65 : 1)
            .animation(reduceMotion ? nil : feedback, value: pressed)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                // Grow only the highlight. The row and scrubber keep their hit regions.
                Circle()
                    .fill(.black.opacity(pressed ? 0.52 : 0))
                    .overlay {
                        Circle().fill(.white.opacity(contrast == .increased ? 0.2 : (pressed ? 0.07 : 0.03)))
                    }
                    .frame(width: diameter, height: diameter)
                    .opacity(hovering && enabled ? 1 : 0)
                    .allowsHitTesting(false)
                    .animation(reduceMotion ? nil : feedback, value: pressed)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Reverse in place on rapid clicks. Music swaps symbols near 75 ms and rebounds near 300 ms.
private struct PlaybackSymbol: View, Animatable {
    var animatableData: CGFloat

    var body: some View {
        let phase = animatableData
        ZStack {
            Image(systemName: "play.fill").opacity(min(1, max(0, 0.39 - phase * 1.08)))
            Image(systemName: "pause.fill").opacity(min(1, max(0, 0.39 + phase * 1.08)))
        }
        .scaleEffect(0.26 + 0.74 * min(1.13, abs(phase)))
    }
}

/// Animate whole SF Symbols so fractional pixel positions never expose a cut edge.
private struct SkipSymbol: View {
    let symbol: String
    let forward: Bool
    let trigger: Bool

    var body: some View {
        let half: CGFloat = 16.5
        KeyframeAnimator(initialValue: CGFloat(0), trigger: trigger) { value in
            if value == 0 || value == 1 {
                Image(systemName: symbol).resizable().frame(width: 2 * half, height: 19.5)
            } else {
                let progress = min(1, max(0, value))
                let outgoing = pow(1 - progress, 3)
                let triangle = Image(systemName: "play.fill").resizable()
                    .frame(width: half, height: 19.5)
                ZStack {
                    triangle.scaleEffect(progress, anchor: .leading).offset(x: -half / 2)
                        .opacity(min(1, progress * 2.4))
                    triangle.offset(x: half * (value - 0.5))
                    triangle.scaleEffect(outgoing, anchor: .trailing).offset(x: half / 2)
                        .opacity(outgoing)
                }
                .frame(width: 2 * half)
                .scaleEffect(x: forward ? 1 : -1, y: 1)
            }
        } keyframes: { current in
            MoveKeyframe(current >= 0.96 ? 0 : current)
            SpringKeyframe(1, duration: 0.52, spring: Spring(mass: 1, stiffness: 161, damping: 15.6),
                           startVelocity: 1.5)
        }
    }
}
