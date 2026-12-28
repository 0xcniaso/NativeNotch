import AppKit
import ServiceManagement
import SwiftUI

enum PrivacyPane: String {
    case audio = "Privacy_ScreenCapture"
    case automation = "Privacy_Automation"

    var url: URL {
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?" + rawValue)!
    }
}

@MainActor
final class SettingsWindow: NSWindow {
    private let state = SettingsState()
    private let returned: (PrivacyPane) -> Void

    init(request: @escaping (Player) -> Void, returned: @escaping (PrivacyPane) -> Void) {
        self.returned = returned
        state.apps = Player.runningAutomationTargets()
        super.init(contentRect: NSRect(x: 0, y: 0, width: 472, height: 340),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "Native Notch Settings"
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenNone, .fullScreenDisallowsTiling]
        let host = NSHostingView(rootView: SettingsView(state: state, request: request) { [weak self] height in
            self?.fitForm(height)
        })
        host.sizingOptions = []
        contentView = host
        standardWindowButton(.miniaturizeButton)?.isEnabled = false
        standardWindowButton(.zoomButton)?.isEnabled = false
        center()
    }

    // Keep the title bar in place as apps appear or help text wraps.
    private func fitForm(_ height: CGFloat) {
        guard height.isFinite, height > 0 else { return }
        let bounds = screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let size = NSSize(width: frame.width, height: ceil(height))
        var target = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        if let bounds { target.size.height = min(target.height, bounds.height) }
        guard abs(target.height - frame.height) >= 1 else { return }
        target.origin = NSPoint(x: frame.minX, y: frame.maxY - target.height)
        if let bounds { target.origin.y = max(target.minY, bounds.minY) }
        setFrame(constrainFrameRect(target, to: screen), display: true)
    }

    func refresh(requesting: Bool? = nil) {
        if let requesting { state.requesting = requesting }
        guard isVisible else { return }
        reloadSettings()
    }

    private func reloadSettings() {
        state.loginStatus = SMAppService.mainApp.status
        state.systemKeyboardNavigation = NSApp.isFullKeyboardAccessEnabled
        state.apps = Player.runningAutomationTargets()
        state.revision += 1
    }

    override func becomeKey() {
        super.becomeKey()
        if let pane = state.opened {
            state.opened = nil
            returned(pane)
        }
        reloadSettings()
    }

    override func close() {
        state.keyboardFocus = false
        makeFirstResponder(nil)
        super.close()
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            state.keyboardFocus = false
        case .keyDown where event.specialKey == .tab || event.specialKey == .backTab:
            state.keyboardFocus = true
            contentView?.layoutSubtreeIfNeeded()
        default: break
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil)
            case "q": NSApp.terminate(nil)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor @Observable
final class SettingsState {
    static let releasesURL = URL(string: "https://github.com/0xcniaso/NativeNotch/releases/latest")!
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    var loginStatus = SMAppService.mainApp.status
    var systemKeyboardNavigation = NSApplication.shared.isFullKeyboardAccessEnabled
    var keyboardFocus = false

    var openAtLogin: Bool {
        get { loginStatus == .enabled }
        set {
            Self.setOpenAtLogin(newValue)
            loginStatus = SMAppService.mainApp.status
        }
    }

    static func setOpenAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status == .enabled { return }
                if service.status != .requiresApproval { try service.register() }
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } else if service.status == .enabled {
                try service.unregister()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t change Open at Login"
            alert.informativeText = "Keep the app in Applications and check Login Items in System Settings."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
        }
    }

    var apps: [Player] = []
    var access: [String: AutomationAccess] = [:]
    var automationHelp: String? {
        if apps.isEmpty { return "Open Music, Spotify, Safari or Chrome to manage access." }
        if apps.contains(where: { access[$0.rawValue] == .denied }) {
            return "In Automation, expand Native Notch to change access."
        }
        return nil
    }
    var revision = 0
    var requesting = false
    var opened: PrivacyPane?

    func manage(_ pane: PrivacyPane) {
        opened = pane
        if !NSWorkspace.shared.open(pane.url) {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        }
    }
}

extension Player {
    static var runningBundleIDs: Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap {
            $0.isTerminated ? nil : $0.bundleIdentifier
        })
    }

    static func runningAutomationTargets(in running: Set<String> = runningBundleIDs) -> [Player] {
        automationTargets.filter { running.contains($0.rawValue) }
    }
}

private struct SettingsView: View {
    @Bindable var state: SettingsState
    let request: (Player) -> Void
    let fitForm: (CGFloat) -> Void

    var body: some View {
        Form {
            Section {
                if state.loginStatus == .requiresApproval {
                    LabeledContent("Open at Login") {
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                            .settingsKeys(state) { SMAppService.openSystemSettingsLoginItems() }
                    }
                } else {
                    Toggle("Open at Login", isOn: $state.openAtLogin)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .settingsKeys(state) { state.openAtLogin.toggle() }
                }
            }

            Section("Permissions") {
                settingsRow("System Audio Recording", icon: "waveform", pane: .audio,
                            detail: "Animates the spectrum without saving audio.",
                            help: "Find Native Notch under System Audio Recording Only.")
            }

            Section {
                settingsRow("Automation", icon: "gearshape.2.fill", pane: .automation,
                            detail: "Adds playback controls and checks the active tab’s title.",
                            help: "Expand Native Notch in Automation to change access.")
                ForEach(state.apps, id: \.rawValue) { player in
                    AppAccessRow(player: player, state: state, request: request)
                }
            } footer: {
                if let help = state.automationHelp { Text(help) }
            }

            Section("About") {
                HStack {
                    if let version = state.version {
                        Text("Version \(version)")
                    }
                    Spacer()
                    Button("View Releases…", action: openReleases)
                        .fixedSize()
                        .settingsKeys(state, action: openReleases)
                        .help("View the latest release on GitHub")
                        .accessibilityHint("Opens the latest GitHub release in your browser.")
                }
                .accessibilityElement(children: .contain)
            }
        }
        .formStyle(.grouped)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
        } action: { _, height in
            fitForm(height)
        }
    }

    private func openReleases() {
        NSWorkspace.shared.open(SettingsState.releasesURL)
    }

    private func settingsRow(_ title: String, icon: String, pane: PrivacyPane,
                             detail: String, help: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(pane == .audio ? Color.blue : Color.secondary)
                .frame(width: 20, height: 20)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Open Settings…") { state.manage(pane) }
                .fixedSize()
                .settingsKeys(state) { state.manage(pane) }
                .help(help)
                .accessibilityLabel("Open \(title) Settings")
                .accessibilityHint(help)
        }
        .accessibilityElement(children: .contain)
    }
}

private extension View {
    // Let AppKit own Tab traversal when the Mac already includes buttons in the key loop.
    @ViewBuilder func settingsKeys(_ state: SettingsState, enabled: Bool = true,
                                   action: @escaping () -> Void) -> some View {
        if state.systemKeyboardNavigation {
            self
        } else {
            playerButtonKeys(enabled: enabled, action: action)
                .focusEffectDisabled(!state.keyboardFocus)
        }
    }
}

private struct AppAccessRow: View {
    let player: Player
    let state: SettingsState
    let request: (Player) -> Void
    private var access: AutomationAccess? { state.access[player.rawValue] }

    var body: some View {
        HStack(spacing: 10) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.rawValue) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().frame(width: 20, height: 20).accessibilityHidden(true)
            }
            Text(player.name).accessibilityHidden(true)
            Spacer()
            switch access {
            case .allowed, .denied:
                status(access == .allowed ? "On" : "Off")
            case .undecided:
                Button("Allow") { request(player) }
                    .settingsKeys(state, enabled: !state.requesting) { request(player) }
                    .disabled(state.requesting)
                    .accessibilityLabel("Allow access to \(player.name)")
            case .notRunning, .unavailable:
                status("Unavailable")
            case nil:
                ProgressView().controlSize(.small).accessibilityLabel("Checking access to \(player.name)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automation.\(player.rawValue)")
        .task(id: state.revision) {
            let result = await AutomationAccess.check(player)
            if !Task.isCancelled { state.access[player.rawValue] = result }
        }
    }

    private func status(_ value: String) -> some View {
        Text(value)
            .foregroundStyle(.secondary)
            .accessibilityLabel(player.name)
            .accessibilityValue(value)
    }
}
