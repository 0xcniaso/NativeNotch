// SPDX-License-Identifier: GPL-3.0-only
import AppKit

// Only the overlay belongs to this process. Leave user desktops untouched.
@MainActor
final class SpaceAnchor {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, UInt64) -> UInt64
    private typealias Level = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias Visibility = @convention(c) (Int32, CFArray) -> Void
    private typealias Attach = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    private typealias Membership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias Destroy = @convention(c) (Int32, UInt64) -> Void
    private static let library = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LOCAL | RTLD_NOW
    )
    private let connection: Int32
    private var space: UInt64
    private let hide: Visibility
    private let destroy: Destroy
    private let attach: Attach
    private let membership: Membership

    init?() {
        guard let library = Self.library else { return nil }
        func resolve<T>(_ name: String, _ type: T.Type) -> T? {
            guard let symbol = dlsym(library, name) else { return nil }
            return unsafeBitCast(symbol, to: type)
        }
        guard let main = resolve("SLSMainConnectionID", Connection.self),
              let create = resolve("SLSSpaceCreate", Create.self),
              let level = resolve("SLSSpaceSetAbsoluteLevel", Level.self),
              let show = resolve("SLSShowSpaces", Visibility.self),
              let hide = resolve("SLSHideSpaces", Visibility.self),
              let destroy = resolve("SLSSpaceDestroy", Destroy.self),
              let attach = resolve("SLSSpaceAddWindowsAndRemoveFromSpaces", Attach.self),
              let membership = resolve("SLSCopySpacesForWindows", Membership.self) else { return nil }
        let cid = main()
        guard cid > 0 else { return nil }
        // Create only an overlay at the default level, below system lock UI.
        let id = create(cid, 1, 0)
        guard id != 0, id != UInt64.max else { return nil }
        guard level(cid, id, 0) == 0 else {
            destroy(cid, id)
            return nil
        }
        show(cid, [NSNumber(value: id)] as CFArray)
        self.connection = cid
        self.space = id
        self.hide = hide
        self.destroy = destroy
        self.attach = attach
        self.membership = membership
    }

    isolated deinit { close() }

    func pin(_ panel: NSPanel) -> Bool {
        guard space != 0, panel.windowNumber > 0 else { return false }
        let windows = [NSNumber(value: panel.windowNumber)] as CFArray
        attach(connection, space, windows, 7)
        return contains(panel)
    }

    func contains(_ panel: NSPanel) -> Bool {
        guard space != 0, panel.windowNumber > 0 else { return false }
        let windows = [NSNumber(value: panel.windowNumber)] as CFArray
        // The extra mask bit includes non-desktop spaces such as this overlay.
        let ids = membership(connection, 15, windows)?.takeRetainedValue() as? [NSNumber]
        return ids == [NSNumber(value: space)]
    }

    func close() {
        guard space != 0 else { return }
        let id = space
        space = 0
        hide(connection, [NSNumber(value: id)] as CFArray)
        destroy(connection, id)
    }
}
