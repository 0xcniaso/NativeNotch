// SPDX-License-Identifier: GPL-3.0-only
// Adapted and modified on 2026-12-26. See NOTICE.md for attribution and changes.

import SwiftUI
import Synchronization

struct NotchShape: Shape, Equatable {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var detached = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = topRadius, b = min(bottomRadius, r.height / 2)
        if detached { return RoundedRectangle(cornerRadius: b, style: .continuous).path(in: r) }
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY),
                   control1: CGPoint(x: r.minX + t, y: r.maxY - b * 0.35),
                   control2: CGPoint(x: r.minX + t + b * 0.35, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b),
                   control1: CGPoint(x: r.maxX - t - b * 0.35, y: r.maxY),
                   control2: CGPoint(x: r.maxX - t, y: r.maxY - b * 0.35))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// The glass, mask and hit region follow the same contour during a gesture.
struct IslandPose: Equatable {
    typealias Values = AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>
    let size: CGSize
    let shape: NotchShape
    let glassTop: CGFloat
    let expansion: CGFloat
    let compact: CGFloat
    let visibility: CGFloat

    var width: CGFloat { size.width + 2 * shape.topRadius }

    init(_ values: Values, camera: CGSize, player: CGSize) {
        let open = min(1, max(0, values.first))
        let wings = min(1 - open, max(0, values.second.first))
        let hover = min(wings, max(0, values.second.second))
        let detached = camera.height == 0
        expansion = open
        compact = detached ? 0 : wings
        // Keep the black camera bridge solid until the controls have faded.
        visibility = detached ? open : min(1, (open + wings) * 2.5)
        size = detached ? player : CGSize(
            width: camera.width + (player.width - camera.width) * open + 72 * wings + 8 * hover,
            height: camera.height + (player.height - camera.height) * open
        )
        shape = NotchShape(topRadius: detached ? 0 : 18 * open + 6 * wings,
                           bottomRadius: detached ? 48 : 10 + 38 * open, detached: detached)
        glassTop = min(size.height, max(camera.height, shape.topRadius))
    }

    var contentOpacity: Double {
        let t = min(1, max(0, (expansion - 0.46) / 0.50))
        return Double(visibility * t * t * (3 - 2 * t))
    }
}

extension Playback {
    var motionTarget: IslandPose.Values {
        let compact: CGFloat = presentation == .compact && !detached ? 1 : 0
        return .init(presentation == .expanded ? 1 : 0, .init(compact, hovering ? compact : 0))
    }

    func pose(_ values: IslandPose.Values) -> IslandPose {
        IslandPose(values, camera: CGSize(width: notchWidth, height: notchHeight), player: expandedSize)
    }
}

private struct PlayerSurface: View {
    let pose: IslandPose
    let bridge: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = pose.shape
        let dark = contrast == .increased
        let reveal = opaque ? 0 : pose.contentOpacity
        ZStack {
            if reveal > 0 {
                // Draw the concave corners only once. Glass under their
                // antialiased edge can leave a bright fringe against the menu bar.
                GlassEffectContainer(spacing: 0) {
                    Color.clear.glassEffect(dark ? .regular : .clear, in: NotchShape(
                        topRadius: 0, bottomRadius: shape.bottomRadius, detached: shape.detached
                    ))
                }
                .padding(.horizontal, shape.topRadius)
                .padding(.top, pose.glassTop)
                .opacity(reveal)
                .transition(.identity)
            }
            if reveal == 0 {
                shape.fill(Color(.sRGB, white: 0, opacity: 1))
                    .transition(.identity)
            } else {
                shape.fill(LinearGradient(stops: [
                    .init(color: .black, location: bridge),
                    .init(color: .black.opacity(1 - (dark ? 0.03 : 0.06) * reveal), location: 0.6),
                    .init(color: .black.opacity(1 - (dark ? 0.08 : 0.16) * reveal), location: 0.8),
                    .init(color: .black.opacity(1 - (dark ? 0.12 : 0.26) * reveal), location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .transition(.identity)
            }
            if dark && pose.contentOpacity > 0 {
                shape.stroke(.white.opacity(0.65 * pose.contentOpacity), lineWidth: 1)
                    .mask { Rectangle().padding(.top, shape.detached ? 0 : 1) }
            }
        }
        .opacity(pose.visibility)
        .accessibilityHidden(true)
    }
}

struct NotchView: View {
    let playback: Playback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var typeScale: CGFloat {
        switch typeSize {
        case .xLarge: 1.1
        case .xxLarge: 1.2
        case .xxxLarge: 1.3
        case .accessibility1: 1.4
        case .accessibility2: 1.55
        case .accessibility3: 1.7
        case .accessibility4: 1.85
        case .accessibility5: 2
        default: 1
        }
    }

    var body: some View {
        AnimatedIsland(playback: playback, animatableData: playback.motionTarget)
            .focusEffectDisabled(!playback.showsKeyboardFocus)
            .transaction { if reduceMotion { $0.animation = nil } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
            .background {
                Text("M").font(.body).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { [typeScale] proxy in
                        min(2, max(typeScale, proxy.size.height / 16))
                    } action: { playback.textScale = $0 }
            }
            .onExitCommand { playback.collapse() }
            .accessibilityAction(.escape) { playback.collapse() }
    }
}

private struct AnimatedIsland: View, Animatable {
    let playback: Playback
    var animatableData: IslandPose.Values

    var body: some View {
        let pose = playback.pose(animatableData)
        let player = playback.expandedSize
        let active = playback.presentation == .expanded
        let bridge = min(0.56, (playback.headerTop + playback.headerHeight) / player.height)
        ZStack(alignment: .top) {
            PlayerSurface(pose: pose, bridge: bridge)
                .frame(width: pose.width, height: pose.size.height)
                .contentShape(pose.shape)
                .onTapGesture {
                    if active { playback.collapse() } else { playback.show() }
                }

            if pose.expansion > 0 || active {
                // Clip the final layout during expansion so text never reflows.
                PlayerView(playback: playback)
                    .frame(width: player.width, height: player.height, alignment: .top)
                    .frame(width: pose.width, height: pose.size.height, alignment: .top)
                    .clipShape(pose.shape)
                    .opacity(pose.contentOpacity)
                    .allowsHitTesting(active && pose.contentOpacity > 0.8)
                    .accessibilityHidden(!active)
                    .transition(.identity)
            }

            // The same cover and spectrum move between both layouts.
            PlayerEdges(playback: playback, pose: pose)
                .frame(width: pose.size.width, height: pose.size.height, alignment: .top)
                .clipped()
                .allowsHitTesting(active && pose.contentOpacity > 0.8)
                .accessibilityHidden(!active)

            if !active {
                Button(action: { playback.show() }) {
                    Color.clear
                        .frame(width: pose.size.width, height: playback.notchHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Now Playing")
                .accessibilityValue(playback.track.map { "\($0.title), \($0.artist)" } ?? "Nothing playing")
                .transition(.identity)
            }
        }
        .frame(width: pose.width, height: pose.size.height, alignment: .top)
        .contentShape(pose.shape)
        .onChange(of: pose, initial: true) { playback.poseChanged?(pose) }
    }
}

private struct PlayerEdges: View {
    let playback: Playback
    let pose: IslandPose
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let open = playback.detached ? 1 : pose.expansion
        let compactSize = min(20, (playback.notchHeight * 0.59).rounded())
        let size = compactSize + (playback.coverSize - compactSize) * open
        let inset = 9 + (playback.headerInset - 9) * open
        let center = playback.notchHeight / 2 * (1 - open)
            + (playback.headerTop + playback.headerHeight / 2) * open
        let player = playback.track?.player
        let canOpen = playback.presentation == .expanded && player != nil && !playback.demo
        HStack(spacing: 0) {
            Button(action: playback.openSource) {
                ArtworkView(playback: playback, size: size, radius: size * 0.215)
            }
            .buttonStyle(CoverStyle())
            .playerButtonKeys(enabled: canOpen, action: playback.openSource)
            .disabled(!canOpen)
            .accessibilityLabel("Open \(player?.name ?? "Player")")
            .accessibilityHidden(player == nil)
            .help(player.map { "Open \($0.name)" } ?? "")
            Spacer(minLength: 0)
            if playback.track != nil {
                Waveform(output: playback.spectrum.output, source: playback.spectrumSource,
                         color: contrast == .increased ? .white : playback.accent.opacity(0.78),
                         expansion: open)
                    .frame(width: 18 + 7 * open, height: compactSize + (25 - compactSize) * open)
                    .offset(x: -5 * open, y: -8 * playback.textScale * open)
            }
        }
        .padding(.horizontal, inset)
        .padding(.top, max(0, center - size / 2))
        .opacity(playback.detached ? pose.contentOpacity : min(1, pose.compact + pose.expansion))
    }
}

private struct CoverStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: configuration.isPressed)
    }
}

/// Isolate meter updates from the rest of the player.
private struct Waveform: View {
    let output: SpectrumOutput
    let source: String?
    let color: Color
    let expansion: CGFloat
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var levels: UInt64 = 0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let pitch = size.width / (5 + expansion)
            let width = max(1, (pitch * 0.60 * scale).rounded()) / scale
            ForEach(0..<6, id: \.self) { index in
                let amplitude = level(index)
                let height = width + (size.height * 0.85 - width) * amplitude
                Capsule().fill(color)
                    .frame(width: width, height: height)
                    .opacity(index == 5 ? expansion : 1)
                    .position(x: (CGFloat(index) + 0.5) * pitch, y: size.height / 2)
            }
        }
        .opacity(levels == 0 ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: source) {
            guard !Task.isCancelled else { return }
            guard source != nil else {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) { levels = 0 }
                return
            }
            var emptyFrames = 0
            var firstSignal: TimeInterval?
            while !Task.isCancelled {
                let next = output.value.exchange(0, ordering: .relaxed)
                emptyFrames = next == 0 ? emptyFrames + 1 : 0
                if next != levels && (next != 0 || emptyFrames >= 3) {
                    let now = ProcessInfo.processInfo.systemUptime
                    if next == 0 { firstSignal = nil }
                    else if firstSignal == nil { firstSignal = now }
                    let elapsed = now - (firstSignal ?? now)
                    let duration = next == 0 ? 0.32 : 0.12 + 0.14 * max(0, 1 - elapsed / 0.28)
                    withAnimation(reduceMotion ? nil : .smooth(duration: duration)) { levels = next }
                }
                try? await Task.sleep(for: .milliseconds(emptyFrames > 8 ? 180 : 66))
            }
        }
    }

    // Both treble bands share the last bar until there's room for six.
    private func level(_ index: Int) -> CGFloat {
        let band = CGFloat((levels >> (8 * index)) & 255) / 255
        guard index == 4 else { return band }
        let treble = CGFloat((levels >> 40) & 255) / 255
        return band + max(0, treble - band) * (1 - expansion)
    }
}

// At 60 Hz the cover turns edge-on after 11 frames. Both faces stay upright.
@MainActor
struct ArtworkTurn {
    static let edge = 11.0 / 60
    static let angle = KeyframeTimeline(initialValue: 0.0) {
        CubicKeyframe(26.5, duration: 5 / 60, startVelocity: 0, endVelocity: 520)
        CubicKeyframe(90, duration: 6 / 60, startVelocity: 520, endVelocity: 675)
        CubicKeyframe(146, duration: 6 / 60, startVelocity: 675, endVelocity: 435)
        CubicKeyframe(180, duration: 6 / 60, startVelocity: 435, endVelocity: 195)
        CubicKeyframe(192, duration: 9 / 60, startVelocity: 195, endVelocity: 0)
        CubicKeyframe(180, duration: 12 / 60, startVelocity: 0, endVelocity: 0)
    }

    let outgoing: NSImage
    var incoming: NSImage
    let start = ProcessInfo.processInfo.systemUptime

    func face(at seconds: Double) -> (image: NSImage, degrees: Double, blur: Double, brightness: Double) {
        let rotation = Self.angle.value(time: min(Self.angle.duration, max(0, seconds)))
        if seconds < Self.edge {
            return (outgoing, rotation, 0.033 * max(0, seconds / Self.edge), 0)
        }
        // The new image loses focus just after the edge, then clears over 30 frames.
        let frames = seconds * 60 - 11
        let onset = min(1, max(0, frames - 2))
        let progress = min(1, max(0, (frames - 3) / 30))
        let blur = 0.076 * onset * (1 - progress) * (1 - 0.25 * progress)
        let brightness = 0.30 * max(0, 1 - frames / 22)
        return (incoming, rotation - 180, blur, brightness)
    }

    // Only the image tilts. The hit target stays flat.
    static func projection(degrees: Double, size: CGFloat) -> ProjectionTransform {
        let half = size / 2
        let tilt = -0.02 * sin(degrees * .pi / 180)
        var transform = ProjectionTransform()
        transform.m11 = 1 + tilt
        transform.m12 = tilt
        transform.m13 = tilt / max(half, 1)
        transform.m31 = -half * tilt
        transform.m32 = -half * tilt
        transform.m33 = 1 - tilt
        return transform
    }
}

struct ArtworkFace: View {
    let image: NSImage
    let size: CGFloat
    let radius: CGFloat
    let highlighted: Bool
    var degrees: Double?
    var blur: Double = 0
    var brightness: Double = 0
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let face = Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            .frame(width: size, height: size)
            .blur(radius: size * blur, opaque: true)
            .brightness(brightness)
            .clipShape(shape)
            .overlay(shape.fill(.white.opacity(highlighted ? 0.06 : 0)))
            .overlay {
                if contrast == .increased && highlighted {
                    shape.strokeBorder(.white, lineWidth: 1)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
        if let degrees {
            // Rasterize the tilted face with space for the near edge before
            // narrowing it. A single projected drawing group clips one side.
            let pixel = 1 / max(1, size * displayScale)
            face.projectionEffect(ArtworkTurn.projection(degrees: degrees, size: size))
                .padding(2)
                .drawingGroup()
                .scaleEffect(x: max(pixel, cos(degrees * .pi / 180)), y: 1)
                .frame(width: size, height: size)
        } else {
            face
        }
    }
}

struct ArtworkView: View {
    let playback: Playback
    let size: CGFloat
    let radius: CGFloat
    @State private var displayed: NSImage?
    @State private var turn: ArtworkTurn?
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        ZStack {
            if let turn, !playback.reduceMotion {
                TimelineView(.animation) { _ in
                    let face = turn.face(at: ProcessInfo.processInfo.systemUptime - turn.start)
                    ArtworkFace(image: face.image, size: size, radius: radius, highlighted: enabled && hovering,
                                degrees: face.degrees, blur: face.blur, brightness: face.brightness)
                }
            } else if let image = displayed ?? playback.artwork {
                ArtworkFace(image: image, size: size, radius: radius, highlighted: enabled && hovering)
            } else if playback.track == nil && !playback.awaitingArtwork {
                Color.white.opacity(0.10)
                    .overlay(Image(systemName: "music.note").font(.system(size: size * 0.42)).foregroundStyle(.secondary))
                    .clipShape(.rect(cornerRadius: radius))
            } else if playback.demo {
                LinearGradient(colors: [.orange, .pink, .indigo], startPoint: .top, endPoint: .bottom)
                    .overlay(Image(systemName: "water.waves").font(.system(size: size * 0.42)))
                    .clipShape(.rect(cornerRadius: radius))
            }
        }
        .frame(width: size, height: size)
        .contentShape(.rect(cornerRadius: radius))
        .onHover { hovering = $0 }
        .task(id: playback.artwork.map(ObjectIdentifier.init)) {
            let previous = displayed
            if previous != nil, playback.presentation == .expanded, !playback.reduceMotion, turn == nil {
                let delay = playback.turnNotBefore - ProcessInfo.processInfo.systemUptime
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            }
            guard !Task.isCancelled else { return }
            displayed = playback.artwork
            guard let previous, let displayed, previous !== displayed,
                  !playback.reduceMotion, playback.presentation != .hidden else { turn = nil; return }
            // Rapid skips change the destination of the current turn.
            if turn != nil { turn?.incoming = displayed }
            else { turn = ArtworkTurn(outgoing: previous, incoming: displayed) }
            guard let start = turn?.start else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            try? await Task.sleep(for: .seconds(max(0, ArtworkTurn.angle.duration - elapsed)))
            if !Task.isCancelled { turn = nil }
        }
        .accessibilityHidden(true)
    }
}

/// Two identical runs let the offset wrap without changing direction.
struct MarqueeCycle: Equatable {
    let width: CGFloat
    static let gap: CGFloat = 26
    static let pause: Double = 3
    var distance: CGFloat { width + Self.gap }
    var duration: Double { distance / 30 }
}

struct MarqueeText: View {
    let text: String
    let font: Font
    var fitToText = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let overflow = textWidth > geo.size.width
            if overflow && !reduceMotion {
                let cycle = MarqueeCycle(width: textWidth)
                let fade: CGFloat = 3.5
                HStack(spacing: MarqueeCycle.gap) {
                    label
                    label
                }
                .fixedSize()
                .offset(x: fade - offset)
                .frame(width: geo.size.width + fade, height: geo.size.height, alignment: .leading)
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: fade)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: fade)
                    }
                }
                // Preserve the first glyph and its alignment with a short line.
                .offset(x: -fade)
                .task(id: cycle) {
                    while !Task.isCancelled {
                        var reset = Transaction()
                        reset.disablesAnimations = true
                        withTransaction(reset) { offset = 0 }
                        do {
                            try await Task.sleep(for: .seconds(MarqueeCycle.pause))
                            withAnimation(.linear(duration: cycle.duration)) { offset = cycle.distance }
                            try await Task.sleep(for: .seconds(cycle.duration))
                        } catch { return }
                    }
                }
            } else {
                Text(text).font(font).lineLimit(1)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                    .help(overflow ? text : "")
            }
        }
        .frame(maxWidth: fitToText && textWidth > 0 ? textWidth.rounded(.up) : nil, alignment: .leading)
        .background {
            label.hidden().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .id(text)
    }

    private var label: some View {
        Text(text).font(font).lineLimit(1).fixedSize()
    }
}
