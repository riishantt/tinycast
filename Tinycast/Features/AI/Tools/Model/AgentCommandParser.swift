import Foundation

/// Splits a shell line where a new program can start, minding quotes so `grep "a|b"` stays one.
struct AgentCommandParser {
    struct Word: Equatable, Sendable {
        /// The word as the shell passes it on, with its quotes and escapes taken off.
        var text: String
        /// Holds a variable or a substitution, so its real value is unknown here.
        var expands = false

        var lowered: String { text.lowercased() }

        /// The variable a leading `NAME=value` sets, or nil for any other word.
        var assignedName: String? {
            guard let equals = text.firstIndex(of: "=") else { return nil }
            let name = text[..<equals]
            guard let first = name.first, first.isLetter || first == "_",
                name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
            else { return nil }
            return String(name)
        }
    }

    struct Result: Equatable, Sendable {
        /// Each program with its arguments, substitutions and subshells included.
        var segments: [[Word]] = []
        /// True for `>` or `>>` onto anything but a standard stream or `/dev/null`.
        var writesFile = false
        /// False when a quote or a substitution never closes.
        var isBalanced = true
    }

    /// The program being read, kept aside while a substitution inside it is read.
    private struct Frame {
        var words: [Word] = []
        var word: Word?
        var redirect: Redirect?
        var isQuoted = false
        var closer: Character?
    }

    private enum Redirect { case input, output, stream }

    private var frame = Frame()
    private var outer: [Frame] = []
    private var result = Result()

    static func parse(_ command: String) -> Result {
        var parser = AgentCommandParser()
        parser.read(Array(command))
        return parser.result
    }

    private mutating func read(_ text: [Character]) {
        var index = 0
        while index < text.count {
            let character = text[index]
            let next = index + 1 < text.count ? text[index + 1] : nil
            index += 1
            if character == "\\" {
                if let next, next != "\n" { append(next) }
                index += 1
            } else if character == "\"" {
                frame.isQuoted.toggle()
                frame.word = frame.word ?? Word(text: "")
            } else if character == "`" {
                if frame.closer == "`" { closeFrame() } else { openFrame(closer: "`") }
            } else if character == "$" {
                append(character, expands: true)
                if next == "(" {
                    openFrame(closer: ")")
                    index += 1
                }
            } else if frame.isQuoted {
                append(character)
            } else if character == "'" {
                guard let end = text[index...].firstIndex(of: "'") else {
                    result.isBalanced = false
                    break
                }
                frame.word = frame.word ?? Word(text: "")
                text[index..<end].forEach { append($0) }
                index = end + 1
            } else {
                index += readUnquoted(character, next: next, following: text[index...])
            }
        }
        if frame.isQuoted || !outer.isEmpty { result.isBalanced = false }
        while !outer.isEmpty { closeFrame() }
        endSegment()
    }

    /// Returns how many of the following characters it used up.
    private mutating func readUnquoted(
        _ character: Character, next: Character?, following: ArraySlice<Character>
    ) -> Int {
        switch character {
        case ">", "<":
            // `2>` names a stream, not an argument.
            if let word = frame.word, !word.text.isEmpty, word.text.allSatisfy(\.isNumber) {
                frame.word = nil
            }
            endWord()
            let marks = following.prefix { ">|!&<".contains($0) }
            let writes = character == ">" || marks.contains(">")
            frame.redirect = !writes ? .input : marks.contains("&") ? .stream : .output
            return marks.count
        case "&" where next == ">":
            endWord()
        case ";", "|", "&", "\n":
            endSegment()
        case "(":
            let isSubshell = frame.word == nil && frame.words.isEmpty && frame.redirect == nil
            openFrame(closer: ")", isPartOfWord: !isSubshell)
        case ")":
            if frame.closer == ")" { closeFrame() } else { result.isBalanced = false }
        case _ where character.isWhitespace:
            endWord()
        default:
            append(character)
        }
        return 0
    }

    private mutating func append(_ character: Character, expands: Bool = false) {
        var word = frame.word ?? Word(text: "")
        word.text.append(character)
        word.expands = word.expands || expands
        frame.word = word
    }

    private mutating func openFrame(closer: Character, isPartOfWord: Bool = true) {
        // What a substitution prints becomes part of this word, whatever that is.
        if isPartOfWord { append("\u{FFFC}", expands: true) }
        outer.append(frame)
        frame = Frame(closer: closer)
    }

    private mutating func closeFrame() {
        if frame.isQuoted { result.isBalanced = false }
        endSegment()
        if let previous = outer.popLast() { frame = previous }
    }

    private mutating func endWord() {
        guard let word = frame.word else { return }
        frame.word = nil
        switch frame.redirect {
        case nil: frame.words.append(word)
        case .input: break
        case .output:
            if !["/dev/null", "/dev/stdout", "/dev/stderr"].contains(word.text) { result.writesFile = true }
        case .stream:
            let isStream = word.text == "-" || word.text.allSatisfy(\.isNumber)
            if !isStream, word.text != "/dev/null" { result.writesFile = true }
        }
        frame.redirect = nil
    }

    private mutating func endSegment() {
        endWord()
        if !frame.words.isEmpty { result.segments.append(frame.words) }
        frame.words = []
        frame.redirect = nil
    }
}
