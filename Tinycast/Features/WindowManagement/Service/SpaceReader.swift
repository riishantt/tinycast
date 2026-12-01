import AppKit

/// The private CGS calls that name the current Space, resolved at runtime like `HIDEventSystem`.
enum SpaceReader {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias ActiveSpace = @convention(c) (Int32) -> UInt64
    private typealias ManagedDisplaySpaces = @convention(c) (Int32, CFString?) -> Unmanaged<CFArray>?

    private struct Functions: @unchecked Sendable {
        let mainConnection: MainConnection
        let activeSpace: ActiveSpace
        let managedDisplaySpaces: ManagedDisplaySpaces
    }

    /// Nil on a macOS without the SPI, which leaves Go to Space and the swipe ends unchecked.
    private static let functions: Functions? = {
        guard
            let handle = dlopen(
                "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        else { return nil }
        func symbol<Function>(_ name: String) -> Function? {
            dlsym(handle, name).map { unsafeBitCast($0, to: Function.self) }
        }
        guard let main: MainConnection = symbol("CGSMainConnectionID"),
            let active: ActiveSpace = symbol("CGSGetActiveSpace"),
            let managed: ManagedDisplaySpaces = symbol("CGSCopyManagedDisplaySpaces")
        else { return nil }
        return Functions(mainConnection: main, activeSpace: active, managedDisplaySpaces: managed)
    }()

    /// The Spaces of the display under the pointer, which is the one a swipe or a chord moves.
    static func cursorDisplay() -> SpaceLayout? {
        guard let functions else { return nil }
        let connection = functions.mainConnection()
        guard connection != 0,
            let displays = functions.managedDisplaySpaces(connection, nil)?.takeRetainedValue()
                as? [[String: Any]]
        else { return nil }
        let active = functions.activeSpace(connection)
        return SpaceLayout.parse(
            displays, display: cursorDisplayIdentifier(), activeSpace: active == 0 ? nil : active)
    }

    private static func cursorDisplayIdentifier() -> String? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(location, 1, &display, &count) == .success, count > 0,
            let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    /// App Exposé's Dock overlay: a swipe inside it moves between its windows, not Spaces.
    static func isAppExposeShowing() -> Bool {
        guard
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]]
        else { return false }
        var overlays = 0
        var panels = 0
        for window in windows where window[kCGWindowOwnerName as String] as? String == "Dock" {
            switch window[kCGWindowLayer as String] as? Int {
            case 18: overlays += 1
            case 20: panels += 1
            default: break
            }
        }
        return overlays > 0 && panels > 0 && panels <= overlays
    }
}
