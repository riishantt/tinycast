import Foundation

/// The order the reader dragged notes into; a note never placed keeps creation order after them.
enum NoteManualOrder {
    /// Hidden, so the listing skips it, and inside the folder, so it travels with the notes.
    static let fileName = ".tinycast-order.json"

    static func apply(_ order: [String], to summaries: [NoteSummary]) -> [NoteSummary] {
        guard !order.isEmpty else { return summaries }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func place(_ summary: NoteSummary) -> Int? { rank[summary.id.rawValue] }
        let placed = summaries.filter { place($0) != nil }.sorted { place($0) ?? 0 < place($1) ?? 0 }
        let unplaced = summaries.filter { place($0) == nil }
        return placed + unplaced
    }

    /// Dropped on a row, a note takes that row's place: below it when dragged down, above when up.
    static func moving(_ id: NoteID, onto target: NoteID, in ids: [NoteID]) -> [NoteID] {
        guard id != target, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else {
            return ids
        }
        var moved = ids
        moved.remove(at: from)
        moved.insert(id, at: to)
        return moved
    }

    /// A rename changes the file name, which is the note's identity, so its place moves with it.
    static func renaming(_ old: NoteID, to new: NoteID, in order: [String]) -> [String] {
        order.map { $0 == old.rawValue ? new.rawValue : $0 }
    }
}
