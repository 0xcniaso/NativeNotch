// SPDX-License-Identifier: GPL-3.0-only
// Adapted and modified on 2026-12-26. See NOTICE.md for attribution and changes.

import AppKit
import MediaWire
import SwiftUI

private final class NotchHostingView: NSHostingView<NotchView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// Keep AppKit's placement coordinates separate from the window list's Quartz coordinates.
struct NotchDisplay {
    let id: CGDirectDisplayID
    let housing: CGRect
    let canvas: CGRect

    init?(id: CGDirectDisplayID, builtIn: Bool, active: Bool, housing: CGRect, canvas: CGRect) {
        guard builtIn, active, !housing.isEmpty, !canvas.isEmpty else { return nil }
        self.id = id
        self.housing = housing
        self.canvas = canvas
    }

    @MainActor static func current() -> NotchDisplay? {
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
                  screen.safeAreaInsets.top > 0, right.minX > left.maxX else { continue }
            let housing = screen.backingAlignedRect(
                CGRect(x: left.maxX, y: screen.frame.maxY - screen.safeAreaInsets.top,
                       width: right.minX - left.maxX, height: screen.safeAreaInsets.top),
                options: .alignAllEdgesNearest)
            let width = max(520, housing.width + 340)
            let height = max(276, housing.height + 236)
            let canvas = screen.backingAlignedRect(
                CGRect(x: housing.midX - width / 2, y: screen.frame.maxY - height,
                       width: width, height: height), options: .alignAllEdgesNearest)
            if let display = NotchDisplay(id: id, builtIn: CGDisplayIsBuiltin(id) != 0,
                                          active: CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0,
                                          housing: housing, canvas: canvas) {
                return display
            }
        }
        return nil
    }
}

@MainActor
final class NotchPanel: NSPanel {
    // Let Mission Control hide the panel, including when SkyLight pins it
    // independently of the desktop being dragged.
    static func panelBehavior(anchored: Bool) -> NSWindow.CollectionBehavior {
        var behavior: NSWindow.CollectionBehavior = [.transient, .fullScreenNone, .ignoresCycle]
        if !anchored { behavior.insert(.canJoinAllSpaces) }
        return behavior
    }

    private let playback: Playback
    private var renderedPose: IslandPose?
    private var displayID: CGDirectDisplayID?
    private var monitors: [Any] = []
    private var presentationObservation: NSKeyValueObservation?
    private var spaceCheck: Task<Void, Never>?
    private var anchor: SpaceAnchor?
    private let useSkyLight: Bool
    private var anchorFailed = false
    private var sessionInactive = false
    private var screensAsleep = false
    var anchored: Bool { anchor?.contains(self) == true }
    private var externalDrag = false
    private var scrollAccum = CGSize.zero
    private var scrollConsumed = false

    init(playback: Playback, useSkyLight: Bool = LaunchOptions.current.useSkyLight) {
        self.playback = playback
        self.useSkyLight = useSkyLight
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Now Playing"
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = Self.panelBehavior(anchored: false)

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(spaceChanged), name: name, object: nil)
        }
        if useSkyLight {
            for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                         NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
                workspace.addObserver(self, selector: #selector(sessionChanged(_:)), name: name, object: nil)
            }
        }
        presentationObservation = NSApp.observe(\.currentSystemPresentationOptions) { [weak self] _, _ in
            Task { @MainActor in self?.spaceChanged() }
        }

        let host = NotchHostingView(rootView: NotchView(playback: playback))
        host.sizingOptions = []
        playback.poseChanged = { [weak self] pose in
            guard let self else { return }
            self.renderedPose = pose
            // A stationary pointer can leave the island as it shrinks.
            guard self.isVisible, !self.externalDrag, !self.playback.fullScreen, !self.playback.menuOpen,
                  !self.playback.scrubbing, !self.playback.detached else { return }
            let inside = self.contains(NSEvent.mouseLocation)
            if self.ignoresMouseEvents == inside { self.ignoresMouseEvents = !inside }
        }
        contentView = host
        NotificationCenter.default.addObserver(
            self, selector: #selector(occlusionChanged),
            name: NSWindow.didChangeOcclusionStateNotification, object: self
        )
        playback.didFinishClosing = { [weak self] in self?.updatePointer() }

        // Track the visible shape only. The transparent animation canvas passes clicks through.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask.union([.leftMouseDown, .rightMouseDown, .leftMouseUp]), handler: { [weak self] event in
            guard let self else { return }
            // Never intercept an external file drag, including a Finder AirDrop drag.
            if event.type == .leftMouseDragged {
                if !self.externalDrag {
                    self.externalDrag = true
                    self.ignoresMouseEvents = true
                }
                return
            }
            self.externalDrag = false
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if self.playback.presentation == .expanded && !self.playback.menuOpen && !self.playback.scrubbing {
                    self.playback.collapse()
                }
                return
            }
            self.updatePointer()
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask.union([.scrollWheel, .leftMouseUp]), handler: { [weak self] event in
            guard let self else { return event }
            guard !self.playback.menuOpen else { return event }
            if event.type == .scrollWheel {
                guard event.window === self, event.hasPreciseScrollingDeltas,
                      !event.phase.isEmpty || !event.momentumPhase.isEmpty,
                      self.contains(NSEvent.mouseLocation) else { return event }
                self.handleScroll(event)
                return nil
            }
            self.updatePointer()
            return event
        }) {
            monitors.append(local)
        }
    }

    override var canBecomeKey: Bool { playback.presentation == .expanded }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { playback.collapse() }

    // Handle unclaimed Space presses only in this panel's responder chain.
    override func keyDown(with event: NSEvent) {
        guard event.charactersIgnoringModifiers == " ",
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              playback.presentation == .expanded, playback.track != nil,
              !playback.fullScreen, !playback.scrubbing, !playback.menuOpen else {
            super.keyDown(with: event)
            return
        }
        if !event.isARepeat { playback.press(.playback) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == ",", let delegate = NSApp.delegate as? AppDelegate {
            delegate.showSettings(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)),
                     keyEquivalent: "").target = NSApp?.delegate
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "").target = NSApp
        return menu
    }

    override func sendEvent(_ event: NSEvent) {
        // Keep Tab traversal available even when system-wide keyboard navigation is off.
        // A hover alone must not hide the current keyboard target.
        let keyboardFocus: Bool?
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            keyboardFocus = false
        case .keyDown where event.specialKey == .tab || event.specialKey == .backTab:
            keyboardFocus = true
        default:
            keyboardFocus = nil
        }
        if let keyboardFocus, keyboardFocus != playback.showsKeyboardFocus {
            playback.showsKeyboardFocus = keyboardFocus
            // Apply the environment change before AppKit moves the first responder.
            contentView?.layoutSubtreeIfNeeded()
        }
        let secondary = event.type == .rightMouseDown ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        if secondary, !playback.fullScreen, !playback.menuOpen, !playback.scrubbing,
           contains(convertPoint(toScreen: event.locationInWindow)), let contentView {
            playback.menuOpen = true
            NSMenu.popUpContextMenu(Self.contextMenu(), with: event, for: contentView)
            playback.menuOpen = false
            updatePointer()
            return
        }
        if event.type == .leftMouseDown, !playback.fullScreen, playback.presentation != .expanded,
           contains(convertPoint(toScreen: event.locationInWindow)) {
            // Request on press while the finger is still on the trackpad.
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
        super.sendEvent(event)
    }

    override func close() {
        spaceCheck?.cancel()
        presentationObservation?.invalidate()
        displayID = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        super.close()
        anchor?.close()
        anchor = nil
    }

    @objc private func occlusionChanged() {
        // Full screen and display sleep have their own
        // orderOut lifecycle. Never order out a transient panel here.
        guard isVisible, !playback.detached, !playback.fullScreen,
              !sessionInactive, !screensAsleep else { return }
        let hidden = !occlusionState.contains(.visible)
        if hidden {
            ignoresMouseEvents = true
            scrollAccum = .zero
            scrollConsumed = false
        }
        playback.setPanelOccluded(hidden)
        if !hidden { updatePointer() }
    }

    @objc func sessionChanged(_ note: Notification) {
        switch note.name {
        case NSWorkspace.sessionDidResignActiveNotification: sessionInactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification: sessionInactive = false
        case NSWorkspace.screensDidSleepNotification: screensAsleep = true
        case NSWorkspace.screensDidWakeNotification:
            screensAsleep = false
            anchorFailed = false
        default: return
        }
        spaceChanged()
        presentationChanged()
    }

    @objc private func spaceChanged() {
        spaceCheck?.cancel()
        refreshVisibility()
        // Spaces and presentation flags settle at different points in the transition.
        spaceCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            if !Task.isCancelled { self?.refreshVisibility() }
        }
    }

    private func refreshVisibility() {
        guard let displayID else { return }
        let bounds = CGDisplayBounds(displayID)
        // The global presentation flag doesn't identify the display that owns the Space.
        let fullScreen = Self.isFullScreen(systemFlag: NSApp.currentSystemPresentationOptions.contains(.fullScreen),
                                           displayCount: NSScreen.screens.count, display: bounds,
                                           windows: Self.visibleWindows())
        playback.setFullScreen(fullScreen)
        playback.setFrontmost(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    // Borderless games and video players can cover a display without creating
    // a full-screen Space. Check window geometry only on desktop changes.
    static func isFullScreen(systemFlag: Bool, displayCount: Int, display: CGRect,
                             windows: @autoclosure () -> [[String: Any]]) -> Bool {
        if displayCount == 1 && systemFlag { return true }
        return windows().contains { window in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  window[kCGWindowOwnerPID as String] as? Int32 != ProcessInfo.processInfo.processIdentifier,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict) else { return false }
            return covers(frame, display: display)
        }
    }

    private static func visibleWindows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                   kCGNullWindowID) as? [[String: Any]] ?? []
    }

    static func covers(_ frame: CGRect, display: CGRect) -> Bool {
        !display.isEmpty && abs(frame.minX - display.minX) <= 0.5 && abs(frame.minY - display.minY) <= 0.5
            && abs(frame.maxX - display.maxX) <= 0.5 && abs(frame.maxY - display.maxY) <= 0.5
    }

    func updateGeometry(_ display: NotchDisplay) {
        displayID = display.id
        playback.setGeometry(width: display.housing.width, height: display.housing.height)
        setFrame(display.canvas, display: true)
        renderedPose = nil
        spaceChanged()
        presentationChanged()
    }

    private var currentPose: IslandPose {
        renderedPose ?? playback.pose(playback.motionTarget)
    }

    private var islandRect: NSRect {
        let width = currentPose.width
        let height = currentPose.size.height
        return NSRect(x: frame.midX - width / 2, y: frame.maxY - height,
                      width: width, height: height)
    }

    func contains(_ point: NSPoint) -> Bool {
        guard !playback.panelOccluded else { return false }
        let rect = islandRect
        guard rect.contains(point) else { return false }
        let local = CGPoint(x: point.x - rect.minX, y: rect.maxY - point.y)
        return currentPose.shape.path(in: CGRect(origin: .zero, size: rect.size)).contains(local)
    }

    private func showPanel() {
        guard useSkyLight, !anchorFailed else { orderFrontRegardless(); return }
        if anchor == nil { anchor = SpaceAnchor() }
        if let anchor {
            collectionBehavior = Self.panelBehavior(anchored: true)
            orderFrontRegardless()
            if anchor.pin(self) { return }
            orderOut(nil)
            anchor.close()
            self.anchor = nil
        }
        // Stay on AppKit until the next display wake if attachment fails.
        anchorFailed = true
        collectionBehavior = Self.panelBehavior(anchored: false)
        orderFrontRegardless()
    }

    func presentationChanged() {
        if playback.presentation != .expanded { playback.showsKeyboardFocus = false }
        if playback.detached || playback.fullScreen || sessionInactive || screensAsleep {
            ignoresMouseEvents = true
            scrollAccum = .zero
            scrollConsumed = false
            if isVisible { orderOut(nil) }
            return
        }
        let expanded = playback.presentation == .expanded
        if !expanded && isKeyWindow { resignKey() }
        if !isVisible { showPanel() }
        if expanded && !isKeyWindow { makeKey() }
        updatePointer()
    }

    // A deliberate click or swipe opens a persistent controller. Crossing
    // the edge only affects hit testing, just as with a transient popover.
    private func updatePointer() {
        guard isVisible, !externalDrag, !playback.fullScreen, !playback.panelOccluded, !playback.menuOpen,
              !playback.detached else { return }
        let inside = contains(NSEvent.mouseLocation)
        if !playback.scrubbing && ignoresMouseEvents == inside { ignoresMouseEvents = !inside }

        if inside != playback.hovering {
            let hover: Animation? = playback.reduceMotion ? nil : .smooth(duration: 0.16)
            withAnimation(hover) { playback.hovering = inside }
        }
    }

    private func handleScroll(_ e: NSEvent) {
        guard e.momentumPhase.isEmpty else { return }
        if e.phase.contains(.began) { scrollAccum = .zero; scrollConsumed = false }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) { scrollAccum = .zero; scrollConsumed = false; return }
        guard !scrollConsumed else { return }
        // Use the physical finger direction for swipe commands.
        let direction: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        scrollAccum.width += direction * e.scrollingDeltaX
        scrollAccum.height += direction * e.scrollingDeltaY
        let threshold: CGFloat = 28
        if abs(scrollAccum.width) > threshold && abs(scrollAccum.width) > abs(scrollAccum.height) {
            scrollConsumed = true
            let action: MediaWire.PlaybackCommand = scrollAccum.width < 0 ? .next : .previous
            guard playback.track?.features.allows(action) == true else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            playback.perform(action)
        } else if abs(scrollAccum.height) > threshold {
            scrollConsumed = true
            guard (scrollAccum.height < 0) != (playback.presentation == .expanded) else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            if scrollAccum.height < 0 {
                playback.show()
            } else {
                playback.collapse()
            }
        }
    }
}
