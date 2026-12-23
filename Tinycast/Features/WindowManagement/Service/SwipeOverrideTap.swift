import CoreGraphics
import Foundation

/// Catches the trackpad's own Space swipe and hands it to `SpaceSwitcher`, which skips the slide.
@MainActor
final class SwipeOverrideTap {
    private enum Field {
        static let eventType = CGEventField(rawValue: 55)!
        static let hidType = CGEventField(rawValue: 110)!
        static let motion = CGEventField(rawValue: 123)!
        static let progress = CGEventField(rawValue: 124)!
        static let velocityX = CGEventField(rawValue: 129)!
        static let velocityY = CGEventField(rawValue: 130)!
        static let phase = CGEventField(rawValue: 132)!
    }

    private static let gestureType: Int64 = 29
    private static let dockControlType: Int64 = 30
    private static let dockSwipeHIDType: Int64 = 23
    private static let horizontalMotion: Int64 = 1

    var onSwipe: ((SpaceDirection) -> Void)?

    /// A replayed slide outlasts the first movement, and the real end would cut it short, so it waits.
    var firesAtEnd = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// A swipe this tap swallowed at its start, whose remaining phases it must swallow too.
    private var tracking = false
    private var fired = false
    private var lastProgress = 0.0

    var isRunning: Bool { tap != nil }

    /// Needs Accessibility; without it the tap is never created and swipes stay the system's.
    func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1 << Self.gestureType) | CGEventMask(1 << Self.dockControlType)
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask,
                callback: { @MainActor _, type, event, userInfo in
                    swipeOverrideTapCallback(type: type, event: event, userInfo: userInfo)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        tracking = false
        fired = false
    }

    /// False swallows the event.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // Whatever was posted while the tap was off never reaches it.
            SpaceSwitcher.forgetSynthetic()
            return true
        }
        let eventType = event.getIntegerValueField(Field.eventType)
        guard eventType == Self.gestureType || eventType == Self.dockControlType else { return true }
        if SpaceSwitcher.consumeSynthetic() { return true }
        // The trackpad's events come from the HID system, which posts as pid 0.
        if event.getIntegerValueField(.eventSourceUnixProcessID) != 0 { return true }
        guard eventType == Self.dockControlType else { return !tracking }
        guard event.getIntegerValueField(Field.hidType) == Self.dockSwipeHIDType,
            event.getIntegerValueField(Field.motion) == Self.horizontalMotion
        else { return true }
        switch event.getIntegerValueField(Field.phase) {
        case 1:
            guard !SpaceReader.isAppExposeShowing() else { return true }
            tracking = true
            fired = false
            lastProgress = 0
            return false
        case 2:
            guard tracking else { return true }
            let progress = event.getDoubleValueField(Field.progress)
            if progress != 0 { lastProgress = progress }
            if !firesAtEnd { fire(progress) }
            return false
        case 4:
            guard tracking else { return true }
            if firesAtEnd { fire(lastProgress) }
            fire(event.getDoubleValueField(Field.velocityX))
            tracking = false
            fired = false
            guard SpaceSwitcher.augmentsEvents else { return false }
            // The macOS 27 Dock needs the real end to close its gesture; stilled, it moves nothing.
            event.setDoubleValueField(Field.progress, value: 0)
            event.setDoubleValueField(Field.velocityX, value: 0)
            event.setDoubleValueField(Field.velocityY, value: 0)
            return true
        case 8:
            tracking = false
            fired = false
            return false
        default:
            return !tracking
        }
    }

    private func fire(_ value: Double) {
        guard !fired, value != 0 else { return }
        fired = true
        onSwipe?(value > 0 ? .next : .previous)
    }
}

@MainActor
private func swipeOverrideTapCallback(
    type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<SwipeOverrideTap>.fromOpaque(userInfo).takeUnretainedValue()
    return tap.handle(type: type, event: event) ? Unmanaged.passUnretained(event) : nil
}
