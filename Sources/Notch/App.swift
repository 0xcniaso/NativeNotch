import AppKit
import SwiftUI
import Synchronization

struct LaunchOptions {
    static let current = LaunchOptions(arguments: CommandLine.arguments)
    let useMediaRemote: Bool
    let useSkyLight: Bool

    init(arguments: [String]) {
        useMediaRemote = !arguments.contains("--apple-events-only")
        useSkyLight = useMediaRemote && !arguments.contains("--no-skylight")
    }
}

@main
struct NativeNotchApplication {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let playback = Playback(demo: CommandLine.arguments.contains("--demo"))
    private var panel: NotchPanel?
    private var settings: SettingsWindow?
    private var permissionTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--check-media") {
            playback.start()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                let source = playback.usingMediaRemote ? "MediaRemote" : "Apple Events"
                print("Source: \(source), track: \(playback.track != nil), playing: \(playback.track?.isPlaying == true), artwork: \(playback.artwork != nil), Spotify: \(playback.track?.player == .spotify)")
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--open-at-login") && !playback.demo {
            SettingsState.setOpenAtLogin(true)
        }
        playback.spectrumEnabled = !playback.demo && !UserDefaults.standard.bool(forKey: "spectrumDisabled")
        playback.requestAutomation = { [weak self] player in self?.requestAccess(for: player) }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(playerProcessChanged(_:)), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(wake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(sleepDisplays), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(accessibilityChanged),
                              name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )

        screenChanged()
        if CommandLine.arguments.contains("--check-spectrum") {
            // Optional startup diagnostic. Report only whether live values changed.
            Task { @MainActor in
                var first: UInt64?
                var active = false
                for _ in 0..<300 {
                    try? await Task.sleep(for: .milliseconds(100))
                    active = active || playback.spectrumSource != nil
                    let value = playback.spectrum.output.value.load(ordering: .relaxed)
                    guard value != 0 else { continue }
                    if let first, value != first {
                        FileHandle.standardOutput.write(Data("Live spectrum: signal verified\n".utf8))
                        return
                    }
                    first = value
                }
                let reason = active ? "no changing signal" : "no eligible playback"
                FileHandle.standardOutput.write(Data("Live spectrum: \(reason)\n".utf8))
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTask?.cancel()
        panel?.close()
        playback.stop()
        playback.spectrum.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let settings, settings.isVisible {
            settings.makeKeyAndOrderFront(nil)
        } else if panel != nil { playback.show() }
        return true
    }

    private var screensAsleep = false

    @objc private func sleepDisplays() {
        screensAsleep = true
        screenChanged()
    }

    @objc private func wake() {
        screensAsleep = false
        screenChanged()
    }

    @objc private func screenChanged() {
        // Release the panel and stop media work until the built-in display returns.
        guard !screensAsleep, let display = NotchDisplay.current() else {
            playback.presentationChanged = nil
            playback.poseChanged = nil
            playback.didFinishClosing = nil
            panel?.close()
            panel = nil
            playback.suspendForDisplay()
            return
        }
        if let panel {
            panel.updateGeometry(display)
            return
        }
        let panel = NotchPanel(playback: playback)
        self.panel = panel
        playback.presentationChanged = { [weak panel] in panel?.presentationChanged() }
        panel.updateGeometry(display)
        playback.start()
    }

    @objc private func accessibilityChanged() { playback.updateAccessibility() }

    @objc private func playerProcessChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard let identifier = app?.bundleIdentifier,
              Player.automationTargets.contains(where: { $0.rawValue == identifier }) else { return }
        settings?.refresh()
        if panel != nil, Player(rawValue: identifier) != nil { playback.refresh() }
    }

    @objc func showSettings(_ sender: Any?) {
        playback.collapse()
        if settings == nil {
            settings = SettingsWindow(request: { [weak self] player in
                self?.requestAccess(for: player)
            }, returned: { [weak self] pane in
                self?.playback.reloadPermissions(audio: pane == .audio)
            })
        }
        settings?.refresh(requesting: permissionTask != nil)
        NSApp.activate()
        settings?.makeKeyAndOrderFront(nil)
    }

    private func requestAccess(for player: Player) {
        guard !playback.demo, permissionTask == nil,
              Player.runningAutomationTargets().contains(player),
              !CommandLine.arguments.contains("--check-spectrum") else { return }
        settings?.refresh(requesting: true)
        permissionTask = Task {
            defer {
                permissionTask = nil
                settings?.refresh(requesting: false)
            }
            guard !Task.isCancelled else { return }
            await playback.requestAutomationIfNeeded(player)
        }
    }
}
