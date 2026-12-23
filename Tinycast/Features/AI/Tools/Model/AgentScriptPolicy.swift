import Foundation

/// Reads the small programs handed to `osascript`, `sed` and `awk`, which can do more than they show.
enum AgentScriptPolicy {
    typealias Verdict = AgentCommandPolicy.Verdict
    typealias Word = AgentCommandParser.Word

    // MARK: - AppleScript

    /// Only inline scripts can be read; a file, standard input or JavaScript always asks.
    static func assess(_ arguments: [Word], changes: String) -> Verdict {
        var lines: [String] = []
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            guard flag.text == "-e", let line = rest.popFirst(), !line.expands else { return .needsApproval }
            lines.append(line.lowered)
        }
        guard !lines.isEmpty else { return .needsApproval }
        let script = lines.joined(separator: " ").split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        // Checked first: a script that runs code can hide anything else it does.
        if matches(script, runsCode) { return .needsApproval }
        return matches(script, changesSomething) ? .destructive(changes) : .safe
    }

    /// Running other code, typing into apps, sending messages, and syntax that hides a phrase.
    private static let runsCode =
        #"\b(script|shell|javascript|execute|keystroke|key code|key down|click|perform action|terminal|iterm2?"#
        + #"|send|administrator|open for access|do)\b|[«¬]|\(\*"#
    private static let changesSomething =
        #"\b(delete|empty|erase|remove|move|duplicate|save|saving|close|clear|write|eject)\b"#

    // MARK: - sed and awk

    /// Printing, deleting from the output and substituting are known; any other script asks.
    static func assessSed(_ arguments: [Word], changes: String) -> Verdict {
        var scripts: [String] = []
        var operands: [String] = []
        var rest = arguments[...]
        while let word = rest.popFirst() {
            guard word.text.hasPrefix("-"), word.text.count > 1 else {
                operands.append(word.text)
                continue
            }
            if word.text.hasPrefix("--in-place") { return .destructive(changes) }
            if word.text.hasPrefix("--") { return .needsApproval }
            let letters = word.text.dropFirst()
            if letters.contains(where: "iI".contains) { return .destructive(changes) }
            guard letters.allSatisfy("nEreul".contains) else { return .needsApproval }
            if letters.last == "e", let script = rest.popFirst() { scripts.append(script.text) }
        }
        if scripts.isEmpty, let first = operands.first { scripts = [first] }
        let known = scripts.allSatisfy { script in
            matches(script, sedScript)
                || script.split(separator: ";").allSatisfy {
                    matches($0.trimmingCharacters(in: .whitespaces), sedScript)
                }
        }
        return known && !scripts.isEmpty ? .safe : .needsApproval
    }

    private static let sedScript =
        #"^(\d+|\$|/[^/]*/)?(,(\d+|\$|/[^/]*/))?!?([pdq=]|s([/|#,])((?!\5).)*\5((?!\5).)*\5[gpI0-9]*)$"#

    /// awk writes with `print >`, and runs programs with `system`, a pipe or `getline`.
    static func assessAwk(_ arguments: [Word], changes: String) -> Verdict {
        var rest = arguments[...]
        while let flag = rest.first, flag.text.hasPrefix("-"), flag.text.count > 1 {
            guard flag.text.hasPrefix("-F") || flag.text.hasPrefix("-v") else { return .needsApproval }
            rest = rest.dropFirst(flag.text.count == 2 ? 2 : 1)
        }
        guard let script = rest.first?.text else { return .needsApproval }
        let plain = script.replacingOccurrences(of: "||", with: " ")
            .replacingOccurrences(of: ">=", with: " ")
        if matches(plain, #"\||\bsystem\b|getline|@"#) { return .needsApproval }
        let writes = plain.split(whereSeparator: { ";{}\n".contains($0) }).contains {
            $0.contains("print") && $0.contains(">")
        }
        return writes ? .destructive(changes) : .safe
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
