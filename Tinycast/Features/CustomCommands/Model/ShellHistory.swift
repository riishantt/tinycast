import Foundation

/// The shell lines shell mode offers again, and the rows it draws from them.
enum ShellHistory {
    static let limit = 30

    struct Row: Identifiable, Equatable, Sendable {
        let command: String
        /// The line being typed, which always leads so ↵ runs what the field says.
        let isTyped: Bool

        var id: String { (isTyped ? "typed-" : "recent-") + command }
    }

    /// Newest first; a repeated line moves to the front instead of appearing twice.
    static func adding(_ command: String, to history: [String]) -> [String] {
        Array(([command] + history.filter { $0 != command }).prefix(limit))
    }

    static func rows(query: String, history: [String]) -> [Row] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return history.map { Row(command: $0, isTyped: false) } }
        let matches = history.filter { $0 != typed && $0.localizedCaseInsensitiveContains(typed) }
        return [Row(command: typed, isTyped: true)] + matches.map { Row(command: $0, isTyped: false) }
    }
}
