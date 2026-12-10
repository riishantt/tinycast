import Foundation
import Testing

@testable import Tinycast

extension NotesSuite {
    @Suite("Manual Order")
    struct NoteManualOrderTests {
        static func note(_ name: String, created: TimeInterval) -> NoteSummary {
            NoteSummary(
                id: NoteID(rawValue: "\(name).md"), title: name, firstLine: nil,
                modifiedAt: Date(timeIntervalSince1970: created),
                createdAt: Date(timeIntervalSince1970: created))
        }

        static let created = [note("A", created: 1), note("B", created: 2), note("C", created: 3)]

        static func names(_ summaries: [NoteSummary]) -> [String] { summaries.map(\.title) }
        static func ids(_ names: String...) -> [NoteID] { names.map { NoteID(rawValue: "\($0).md") } }

        @Test func noOrderKeepsCreationOrder() {
            #expect(Self.names(NoteManualOrder.apply([], to: Self.created)) == ["A", "B", "C"])
        }

        @Test func placedNotesLeadAndANewOneFollows() {
            let order = ["C.md", "A.md"]
            #expect(Self.names(NoteManualOrder.apply(order, to: Self.created)) == ["C", "A", "B"])
        }

        @Test func aGoneNoteInTheOrderIsIgnored() {
            let order = ["Gone.md", "B.md"]
            #expect(Self.names(NoteManualOrder.apply(order, to: Self.created)) == ["B", "A", "C"])
        }

        @Test func draggedDownANoteLandsBelowTheTarget() {
            let moved = NoteManualOrder.moving(
                NoteID(rawValue: "A.md"), onto: NoteID(rawValue: "C.md"), in: Self.ids("A", "B", "C", "D"))
            #expect(moved == Self.ids("B", "C", "A", "D"))
        }

        @Test func draggedUpANoteLandsAboveTheTarget() {
            let moved = NoteManualOrder.moving(
                NoteID(rawValue: "D.md"), onto: NoteID(rawValue: "B.md"), in: Self.ids("A", "B", "C", "D"))
            #expect(moved == Self.ids("A", "D", "B", "C"))
        }

        @Test func droppingOnItselfOrAnUnknownNoteChangesNothing() {
            let ids = Self.ids("A", "B")
            let first = NoteID(rawValue: "A.md")
            #expect(NoteManualOrder.moving(first, onto: first, in: ids) == ids)
            #expect(NoteManualOrder.moving(NoteID(rawValue: "X.md"), onto: first, in: ids) == ids)
        }

        @Test func aRenameKeepsTheNotesPlace() {
            let renamed = NoteManualOrder.renaming(
                NoteID(rawValue: "B.md"), to: NoteID(rawValue: "Bee.md"), in: ["C.md", "B.md", "A.md"])
            #expect(renamed == ["C.md", "Bee.md", "A.md"])
        }
    }
}
