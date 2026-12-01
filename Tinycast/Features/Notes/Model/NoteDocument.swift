import Foundation

struct NoteID: RawRepresentable, Hashable, Sendable {
    let rawValue: String
}

struct NoteSummary: Identifiable, Sendable, Equatable {
    let id: NoteID
    let title: String
    /// Stands in for `title` while the note is still unnamed; nil once the user names it.
    let firstLine: String?
    let modifiedAt: Date
    let createdAt: Date

    var displayTitle: String { firstLine ?? NoteTitle.displayName(title) }
}

extension [NoteSummary] {
    /// The list reads in creation order, so the note to open by default is found by its last edit.
    var mostRecentlyEdited: NoteSummary? { self.max { $0.modifiedAt < $1.modifiedAt } }
}

struct NoteSearchResult: Identifiable, Sendable, Equatable {
    var id: NoteID { summary.id }
    let summary: NoteSummary
    let score: Int
}

struct NoteDocument: Sendable, Equatable {
    let id: NoteID
    let source: String
}

struct NoteEditorInput: Sendable, Equatable {
    let id: NoteID
    let source: String
    let epoch: Int
}
