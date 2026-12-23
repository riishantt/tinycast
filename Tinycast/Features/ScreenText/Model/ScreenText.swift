import Foundation

/// What one screen capture came to; only `text` touches the clipboard.
enum ScreenText: Equatable, Sendable {
    case text(String)
    case noText
    case cancelled
    case permissionOff

    /// Recognized lines flow into one, so text wrapped on screen pastes as a sentence.
    init(recognized: String) {
        let text = recognized.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        self = text.isEmpty ? .noText : .text(text)
    }
}
