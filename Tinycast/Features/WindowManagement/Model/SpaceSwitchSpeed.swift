import Foundation

/// How a Space switch looks. docs/features/window-management.md#switching-speed
enum SpaceSwitchSpeed: String, CaseIterable, Identifiable, Sendable {
    case instant
    case fast
    case normal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .instant: String(localized: "Instant")
        case .fast: String(localized: "Fast")
        case .normal: String(localized: "Normal")
        }
    }

    var detail: String {
        switch self {
        case .instant: String(localized: "Switches at once, without a slide.")
        case .fast: String(localized: "A short slide to the next Space.")
        case .normal: String(localized: "A full slide. Trackpad swipes stay macOS's own.")
        }
    }

    /// Changed events in one slide, `SpaceGesture.phaseDelay` apart; zero posts the bare fling.
    private var frames: Int {
        switch self {
        case .instant: 0
        case .fast: 14
        case .normal: 45
        }
    }

    /// How much of a Space the slide has covered at each event, eased at both ends and ending on 1.
    var slide: [Double] {
        guard frames > 0 else { return [] }
        return (1...frames).map { frame in
            let time = Double(frame) / Double(frames)
            return time * time * (3 - 2 * time)
        }
    }

    /// Normal leaves the trackpad alone; the others replay its swipe at their own speed.
    var overridesTrackpad: Bool { self != .normal }
}
