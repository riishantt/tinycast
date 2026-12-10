import Foundation

/// What a model's shell command may do on its own. It reads the command as text, so it errs
/// toward asking: anything it cannot place needs the reader's approval, and the reader sees the
/// exact command before it runs.
enum AgentCommandPolicy {
    enum Verdict: Equatable, Sendable {
        /// Only reads or opens something, so a reader who allowed that may skip the question.
        case safe
        case needsApproval
        /// Deletes, overwrites, moves or stops something; always asked, with a warning.
        case destructive(String)
        /// Never runs, whatever the reader answers.
        case blocked(String)
    }

    static func assess(_ command: String) -> Verdict {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .blocked(String(localized: "The command is empty.")) }
        let lowered = trimmed.lowercased()
        if let reason = blockedPhrase(in: lowered) { return .blocked(reason) }
        let segments = self.segments(of: lowered)
        var verdicts = segments.map(assess(segment:))
        if writesFile(lowered) {
            verdicts.append(.destructive(String(localized: "It writes over a file.")))
        }
        if let blocked = verdicts.first(where: { if case .blocked = $0 { true } else { false } }) {
            return blocked
        }
        if let destructive = verdicts.first(where: { if case .destructive = $0 { true } else { false } }) {
            return destructive
        }
        return verdicts.allSatisfy { $0 == .safe } ? .safe : .needsApproval
    }

    // MARK: - Segments

    /// Every place a new program can start: chains, pipes, subshells and substitutions.
    static func segments(of command: String) -> [[String]] {
        var separated = command
        for separator in ["&&", "||", "$(", ";", "|", "&", "`", "(", ")", "{", "}", "\n"] {
            separated = separated.replacingOccurrences(of: separator, with: "\u{0}")
        }
        return separated.split(separator: "\u{0}").map(words).filter { !$0.isEmpty }
    }

    private static func words(_ segment: Substring) -> [String] {
        segment.split(whereSeparator: \.isWhitespace).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        .filter { !$0.isEmpty }
    }

    /// The program a segment runs, past variable assignments and wrappers that run what follows.
    static func program(of words: [String]) -> (name: String, arguments: [String])? {
        var rest = words[...]
        while let first = rest.first,
            first.contains("=") && !first.hasPrefix("-") || wrappers.contains(first)
                || (first.hasPrefix("-") && rest.startIndex != words.startIndex)
        {
            rest = rest.dropFirst()
        }
        guard let first = rest.first else { return nil }
        let name = first.split(separator: "/").last.map(String.init) ?? first
        return (name, Array(rest.dropFirst()))
    }

    private static let wrappers: Set<String> = [
        "command", "builtin", "exec", "nohup", "time", "env", "nice", "caffeinate", "xargs", "noglob"
    ]

    // MARK: - Rules

    private static func assess(segment words: [String]) -> Verdict {
        guard let (name, arguments) = program(of: words) else { return .safe }
        let joined = arguments.joined(separator: " ")
        switch name {
        case "sudo", "su", "doas", "shutdown", "reboot", "halt", "poweroff", "csrutil", "nvram",
            "fdesetup", "bless", "systemsetup", "mkfs", "newfs_apfs", "newfs_hfs", "srm":
            return .blocked(power.contains(name) ? powerReason : systemReason)
        case "pmset":
            return arguments.first == "-g" ? .safe : .blocked(powerReason)
        case "launchctl":
            if ["reboot", "halt"].contains(arguments.first ?? "") { return .blocked(powerReason) }
            return .needsApproval
        case "diskutil":
            let erases = ["erase", "zero", "random", "secureerase", "partition", "reformat", "delete"]
            if arguments.contains(where: { argument in erases.contains { argument.contains($0) } }) {
                return .blocked(systemReason)
            }
            return .needsApproval
        case "dd":
            return joined.contains("of=/dev") ? .blocked(systemReason) : .needsApproval
        case "killall", "pkill":
            if arguments.contains(where: { ["loginwindow", "windowserver"].contains($0) }) {
                return .blocked(powerReason)
            }
            return .destructive(stopReason)
        case "kill":
            return arguments.contains("1") ? .blocked(powerReason) : .destructive(stopReason)
        case "rm", "rmdir", "unlink", "trash", "shred", "truncate":
            if erasesEverything(arguments) { return .blocked(homeReason) }
            return .destructive(deleteReason)
        case "mv", "chmod", "chown", "chflags", "ditto", "rsync", "tccutil":
            return .destructive(changeReason)
        case "find":
            return arguments.contains(where: { ["-delete", "-exec", "-execdir", "-ok"].contains($0) })
                ? .destructive(deleteReason) : .safe
        case "git":
            let rewrites = ["clean", "reset", "rm", "checkout", "restore", "push"]
            return rewrites.contains(arguments.first ?? "") ? .destructive(changeReason) : .needsApproval
        case "defaults":
            if arguments.first == "read" { return .safe }
            return arguments.first == "delete" ? .destructive(changeReason) : .needsApproval
        case "osascript":
            return .needsApproval
        case "open":
            return opensSafely(arguments) ? .safe : .needsApproval
        default:
            return readOnly.contains(name) ? .safe : .needsApproval
        }
    }

    /// AppleScript and System Events reach power and session controls without any shell program.
    private static func blockedPhrase(in command: String) -> String? {
        let phrases = [
            "shut down", "restart", "log out", "logout", "sleepnow", "sleep now", "«event aevtrsdn»",
            "«event aevtrrst»", "«event aevtrlgo»"
        ]
        guard command.contains("osascript") || command.contains("tell application") else { return nil }
        if phrases.contains(where: command.contains) { return powerReason }
        if command.contains("system events"), command.contains(" to sleep") { return powerReason }
        return nil
    }

    private static func erasesEverything(_ arguments: [String]) -> Bool {
        let roots: Set<String> = [
            "/", "/*", "~", "~/", "~/*", "$home", "$home/", "$home/*", "${home}", "/users", "/system",
            "/applications", "/library", "."
        ]
        return arguments.contains { roots.contains($0) }
    }

    /// `>` and `>>` write a file; the standard streams and `/dev/null` are not files to lose.
    private static func writesFile(_ command: String) -> Bool {
        var stripped = command
        for harmless in ["2>&1", "1>&2", ">&2", ">/dev/null", "> /dev/null", ">>/dev/null", ">> /dev/null"] {
            stripped = stripped.replacingOccurrences(of: harmless, with: "")
        }
        return stripped.contains(">")
    }

    /// A URL, an app or a document opens; a script or an installer handed to `open` runs.
    private static func opensSafely(_ arguments: [String]) -> Bool {
        let runs = [".command", ".sh", ".tool", ".pkg", ".mpkg", ".terminal", ".workflow", ".scpt"]
        return !arguments.contains { argument in runs.contains { argument.hasSuffix($0) } }
    }

    private static let readOnly: Set<String> = [
        "ls", "pwd", "date", "cal", "whoami", "id", "uname", "sw_vers", "uptime", "df", "du", "which",
        "whereis", "type", "echo", "printf", "mdfind", "mdls", "ps", "system_profiler", "say", "sleep",
        "wc", "true", "hostname", "stat", "file", "vm_stat", "top", "pgrep", "lsappinfo"
    ]

    private static let power: Set<String> = ["shutdown", "reboot", "halt", "poweroff"]

    private static var powerReason: String {
        String(localized: "Shutting down, restarting, sleeping or logging out the Mac is blocked.")
    }
    private static var systemReason: String {
        String(localized: "Administrator commands and changes to disks or system security are blocked.")
    }
    private static var homeReason: String {
        String(localized: "Deleting a whole disk, the home folder or a system folder is blocked.")
    }
    private static var deleteReason: String { String(localized: "It deletes files.") }
    private static var changeReason: String {
        String(localized: "It moves, changes or overwrites files or settings.")
    }
    private static var stopReason: String { String(localized: "It quits running apps or processes.") }
}
