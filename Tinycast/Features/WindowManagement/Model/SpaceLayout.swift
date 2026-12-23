import Foundation

/// Where one display stands among its Spaces, as `CGSCopyManagedDisplaySpaces` reports it.
struct SpaceLayout: Equatable, Sendable {
    let displayID: String
    /// Zero-based, in Mission Control's left-to-right order.
    let index: Int
    let count: Int

    /// The display named by `display`, else the first; nil when its current Space isn't listed.
    static func parse(
        _ displays: [[String: Any]], display: String?, activeSpace: UInt64?
    )
        -> SpaceLayout?
    {
        let chosen =
            displays.first { display != nil && $0["Display Identifier"] as? String == display }
            ?? displays.first
        guard let chosen, let spaces = chosen["Spaces"] as? [[String: Any]] else { return nil }
        let ids = spaces.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
        let current =
            ((chosen["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value
            ?? activeSpace
        guard !ids.isEmpty, let current, let index = ids.firstIndex(of: current) else { return nil }
        return SpaceLayout(
            displayID: chosen["Display Identifier"] as? String ?? "", index: index, count: ids.count)
    }

    func with(index: Int) -> SpaceLayout {
        SpaceLayout(displayID: displayID, index: index, count: count)
    }

    /// Past either end the Dock on macOS 27 can wedge on a black screen, so the ends are walls.
    func canMove(_ direction: SpaceDirection) -> Bool {
        direction == .next ? index + 1 < count : index > 0
    }

    /// The moves from here to another Space on the same display; empty when already there.
    func steps(to other: Int) -> [SpaceDirection] {
        let target = min(max(other, 0), count - 1)
        return Array(repeating: target > index ? .next : .previous, count: abs(target - index))
    }

    /// The Space a move lands on, clamped to the ends.
    func target(_ direction: SpaceDirection) -> Int {
        direction == .next ? min(index + 1, count - 1) : max(index - 1, 0)
    }
}
