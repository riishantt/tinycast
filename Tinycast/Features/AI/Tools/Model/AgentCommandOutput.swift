import Foundation

/// A command runs under a terminal, so its output carries colour codes the model has no use for.
enum AgentCommandOutput {
    /// A CSI sequence, an OSC title ending in BEL, or a lone two-byte escape.
    private static let escapes = "\u{1B}(\\[[0-9;?]*[ -/]*[@-~]|\\][^\u{07}]*\u{07}|.)"

    static func clean(_ output: String, limit: Int) -> String {
        var text = output.replacingOccurrences(of: "\r\n", with: "\n")
        if let expression = try? NSRegularExpression(pattern: escapes) {
            text = expression.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        text = text.replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        // Both ends: a long listing's start says what it is, and its end says how it finished.
        let half = limit / 2
        return String(text.prefix(half)) + "\n[…cut…]\n" + String(text.suffix(half))
    }
}
