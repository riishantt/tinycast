import CoreGraphics
import Foundation
import Synchronization

/// Switches Space with a synthetic Dock swipe, which skips or times macOS's sliding transition.
@MainActor
final class SpaceSwitcher {
    /// The running OS decides whether the payload is required, so this cannot be `#available`.
    nonisolated static let augmentsEvents = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0))

    /// CGS reports the old Space while the Dock is still settling, so a fresh landing is trusted.
    private nonisolated static let predictionLifetime = Duration.seconds(1)

    /// The live answer trails the Dock by up to a second, so only one still wrong after this counts.
    private nonisolated static let landingTimeout = Duration.milliseconds(1200)

    var speed = SpaceSwitchSpeed.instant

    private var gesture: Task<Void, Never>?
    /// Watches where a slide landed; the next switch supersedes it.
    private var landing: Task<Void, Never>?
    private var prediction: (layout: SpaceLayout, at: ContinuousClock.Instant)?

    /// A second gesture overlapping the first makes the Dock move two Spaces, so it is dropped.
    func perform(_ direction: SpaceDirection) {
        guard gesture == nil, Permissions.ensureAccessibility() else { return }
        if let layout = currentLayout() {
            // Past the last Space the macOS 27 Dock can wedge on a black screen.
            guard layout.canMove(direction) else { return }
            predict(layout.with(index: layout.target(direction)))
        } else {
            prediction = nil
        }
        run([direction], speed: speed)
    }

    /// A real trackpad swipe the override caught; the same walls apply.
    func performSwipe(_ direction: SpaceDirection) {
        guard gesture == nil else { return }
        if let layout = currentLayout() {
            guard layout.canMove(direction) else { return }
            predict(layout.with(index: layout.target(direction)))
        } else {
            prediction = nil
        }
        run([direction], speed: speed)
    }

    /// One whole gesture per step, in sequence; the display's last Space is as far as it goes.
    func switchTo(number: Int) {
        guard gesture == nil, Permissions.ensureAccessibility(), let layout = currentLayout()
        else { return }
        let steps = layout.steps(to: number - 1)
        guard !steps.isEmpty else { return }
        predict(layout.with(index: layout.index + (steps[0] == .next ? steps.count : -steps.count)))
        run(steps, speed: speed)
    }

    private func run(_ steps: [SpaceDirection], speed: SpaceSwitchSpeed, corrections: Int = 2) {
        landing?.cancel()
        landing = nil
        let target = prediction?.layout
        gesture = Task {
            for direction in steps {
                await Self.post(direction, speed: speed)
                if steps.count > 1 { try? await Task.sleep(for: SpaceGesture.phaseDelay) }
            }
            gesture = nil
            guard self.speed != .instant, let target, target == prediction?.layout else { return }
            // A long walk outlives the prediction made at its start.
            predict(target)
            landing = Task { await settle(on: target, corrections: corrections) }
        }
    }

    /// A slide the Dock dropped or cut short is finished with instant steps, so it ends where asked.
    private func settle(on target: SpaceLayout, corrections: Int) async {
        guard corrections > 0 else { return }
        let deadline = ContinuousClock.now + Self.landingTimeout
        var live = SpaceReader.cursorDisplay()
        while live != target, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            live = SpaceReader.cursorDisplay()
        }
        // A pointer on another display, or a Space added since, makes the target meaningless.
        guard let live, live.displayID == target.displayID, live.count == target.count, gesture == nil
        else { return }
        let steps = live.steps(to: target.index)
        guard !steps.isEmpty else { return }
        predict(target)
        run(steps, speed: .instant, corrections: corrections - 1)
    }

    private func currentLayout() -> SpaceLayout? {
        guard let live = SpaceReader.cursorDisplay() else { return nil }
        guard let prediction, prediction.layout.displayID == live.displayID,
            ContinuousClock.now - prediction.at < Self.predictionLifetime
        else { return live }
        return prediction.layout
    }

    private func predict(_ layout: SpaceLayout) {
        prediction = (layout, ContinuousClock.now)
    }

    // MARK: - Synthetic events

    private struct Synthetic {
        var pending = 0
        var lastPost: ContinuousClock.Instant?
    }

    private nonisolated static let synthetic = Mutex(Synthetic())

    /// From macOS 27 Tinycast's own swipes reach an event tap as if from the trackpad.
    nonisolated static func consumeSynthetic() -> Bool {
        synthetic.withLock { state in
            guard state.pending > 0, let lastPost = state.lastPost,
                ContinuousClock.now - lastPost < predictionLifetime
            else {
                state.pending = 0
                return false
            }
            state.pending -= 1
            return true
        }
    }

    nonisolated static func forgetSynthetic() {
        synthetic.withLock { $0.pending = 0 }
    }

    /// The key is absent until the user first changes it, and macOS defaults it to on.
    private nonisolated static var naturalScrolling: Bool {
        UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
    }

    private nonisolated static func post(_ direction: SpaceDirection, speed: SpaceSwitchSpeed) async {
        // macOS 27 applies Natural Scrolling to a synthetic swipe, so the sign is undone here.
        let direction = augmentsEvents && naturalScrolling ? direction.reversed : direction
        for (phase, motion) in SpaceGesture.slide(speed) {
            guard let event = event(phase: phase, direction: direction, motion: motion) else { return }
            let companion = augmentsEvents ? Self.companion() : nil
            synthetic.withLock {
                $0.pending += companion == nil ? 1 : 2
                $0.lastPost = ContinuousClock.now
            }
            event.post(tap: .cgSessionEventTap)
            companion?.post(tap: .cgSessionEventTap)
            guard phase != .ended, augmentsEvents || speed != .instant else { continue }
            try? await Task.sleep(for: SpaceGesture.phaseDelay)
        }
    }

    private nonisolated static func event(
        phase: SpaceGesture.Phase, direction: SpaceDirection, motion: SpaceGesture.Motion
    ) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        // A freshly created event carries no timestamp, which the payload cannot be built without.
        let timestamp = mach_absolute_time()
        let fields = SpaceGesture.fields(
            phase: phase, direction: direction, augmented: augmentsEvents, timestamp: timestamp,
            motion: motion)
        for field in fields {
            guard let key = CGEventField(rawValue: field.raw) else { continue }
            switch field.value {
            case .integer(let value): event.setIntegerValueField(key, value: value)
            case .double(let value): event.setDoubleValueField(key, value: value)
            }
        }
        guard augmentsEvents else { return event }
        let payload = SpaceGesture.payload(
            phase: phase, direction: direction, timestamp: timestamp, motion: motion)
        return augmented(event, payload: payload)
    }

    private nonisolated static func companion() -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        for field in SpaceGesture.companionFields {
            guard let key = CGEventField(rawValue: field.raw), case .integer(let value) = field.value
            else { continue }
            event.setIntegerValueField(key, value: value)
        }
        return event
    }

    /// No setter reaches field 4205, so the payload is spliced into the serialized event instead.
    private nonisolated static func augmented(_ event: CGEvent, payload: Data) -> CGEvent? {
        guard var bytes = event.__data(allocator: nil) as Data?,
            bytes.starts(with: SpaceGesture.dataVersion)
        else { return nil }
        bytes.append(contentsOf: SpaceGesture.payloadRecordHeader(payloadCount: payload.count))
        bytes.append(payload)
        return CGEvent(withDataAllocator: nil, data: bytes as CFData)
    }
}
