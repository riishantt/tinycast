import Foundation

/// What a model's shell command may do on its own. It reads the command as text, so it errs
/// toward asking: anything it cannot place needs the reader's approval, and the reader sees the
/// exact command before it runs.
enum AgentCommandPolicy {
    enum Verdict: Equatable, Sendable {
        /// Only reads, opens or drives an app, so a reader who allowed that may skip the question.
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
        if let reason = blockedPhrase(in: trimmed.lowercased()) { return .blocked(reason) }
        let parsed = AgentCommandParser.parse(trimmed)
        let opensScript = parsed.segments.joined().contains { runsWhenOpened($0.lowered) }
        var verdicts = parsed.segments.map { assess(segment: $0, opensScript: opensScript) }
        if parsed.writesFile { verdicts.append(.destructive(String(localized: "It writes over a file."))) }
        // Text this cannot follow is never read as harmless.
        if !parsed.isBalanced { verdicts.append(.needsApproval) }
        if let blocked = verdicts.first(where: { if case .blocked = $0 { true } else { false } }) {
            return blocked
        }
        if let destructive = verdicts.first(where: { if case .destructive = $0 { true } else { false } }) {
            return destructive
        }
        return verdicts.allSatisfy { $0 == .safe } ? .safe : .needsApproval
    }

    // MARK: - Programs

    /// What a segment runs, past variable assignments and wrappers that run what follows.
    struct Program: Equatable {
        var name: String
        var arguments: [AgentCommandParser.Word]
        /// Its own arguments may arrive from a pipe, where this cannot read them.
        var takesPipedArguments = false
        /// Named by a path outside the system's and Homebrew's folders, or run with a changed PATH.
        var isUntrusted = false
    }

    static func program(of words: [AgentCommandParser.Word]) -> Program? {
        var rest = words[...]
        var piped = false
        var untrusted = false
        while let first = rest.first {
            if shellKeywords.contains(first.text) {
                rest = rest.dropFirst()
            } else if let name = first.assignedName {
                if name.lowercased() == "path" || name.hasPrefix("DYLD_") || name == "ZDOTDIR" {
                    untrusted = true
                }
                rest = rest.dropFirst()
            } else if wrappers.contains(first.lowered) {
                rest = rest.dropFirst()
                let isXargs = first.lowered == "xargs"
                piped = piped || isXargs
                let valued = isXargs ? xargsValueFlags : first.lowered == "nice" ? ["-n"] : []
                while let flag = rest.first, flag.text.hasPrefix("-") {
                    // `env -S` splits a string into a command, which the flag would hide.
                    if first.lowered == "env" { untrusted = true }
                    rest = rest.dropFirst(valued.contains(flag.text) ? 2 : 1)
                }
            } else {
                break
            }
        }
        guard let first = rest.first else {
            return untrusted ? Program(name: "", arguments: [], isUntrusted: true) : nil
        }
        let path = first.lowered.split(separator: "/", omittingEmptySubsequences: false)
        if path.count > 1, !trustedFolders.contains(path.dropLast().joined(separator: "/")) {
            untrusted = true
        }
        return Program(
            name: path.last.map(String.init) ?? first.lowered, arguments: Array(rest.dropFirst()),
            takesPipedArguments: piped, isUntrusted: untrusted)
    }

    private static let wrappers: Set<String> = [
        "command", "builtin", "exec", "nohup", "time", "env", "nice", "caffeinate", "xargs", "noglob"
    ]
    private static let xargsValueFlags = ["-I", "-J", "-L", "-n", "-P", "-R", "-S", "-E", "-s"]
    private static let shellKeywords: Set<String> = [
        "if", "then", "elif", "else", "fi", "while", "until", "do", "done", "{", "}", "!"
    ]
    private static let trustedFolders: Set<String> = [
        "/bin", "/sbin", "/usr/bin", "/usr/sbin", "/usr/local/bin", "/opt/homebrew/bin"
    ]

    // MARK: - Rules

    private static func assess(
        segment words: [AgentCommandParser.Word], opensScript: Bool
    ) -> Verdict {
        guard let program = program(of: words) else { return .safe }
        let verdict = assess(program, opensScript: opensScript)
        return program.isUntrusted && verdict == .safe ? .needsApproval : verdict
    }

    private static func assess(_ program: Program, opensScript: Bool) -> Verdict {
        let arguments = program.arguments.map(\.lowered)
        switch program.name {
        case "sudo", "su", "doas", "shutdown", "reboot", "halt", "poweroff", "csrutil", "nvram",
            "fdesetup", "bless", "systemsetup", "mkfs", "newfs_apfs", "newfs_hfs", "srm":
            return .blocked(power.contains(program.name) ? powerReason : systemReason)
        case "pmset":
            return arguments.first == "-g" ? .safe : .blocked(powerReason)
        case "launchctl":
            if ["reboot", "halt"].contains(arguments.first ?? "") { return .blocked(powerReason) }
            return .needsApproval
        case "diskutil":
            return assessDiskutil(arguments)
        case "dd":
            return arguments.contains { $0.hasPrefix("of=/dev") } ? .blocked(systemReason) : .needsApproval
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
        case "git":
            let rewrites = ["clean", "reset", "rm", "checkout", "restore", "push"]
            return rewrites.contains(arguments.first ?? "") ? .destructive(changeReason) : .needsApproval
        case "defaults":
            if arguments.first == "read" { return .safe }
            return arguments.first == "delete" ? .destructive(changeReason) : .needsApproval
        case "osascript":
            return program.takesPipedArguments
                ? .needsApproval : AgentScriptPolicy.assess(program.arguments, changes: changeReason)
        case "open":
            return opensScript || opensIndirectly(arguments) ? .needsApproval : .safe
        case "for":
            return .safe
        default:
            if readOnly.contains(program.name) { return .safe }
            return assessFilter(program)
        }
    }

    private static func assessDiskutil(_ arguments: [String]) -> Verdict {
        let erases = ["erase", "zero", "random", "secureerase", "partition", "reformat", "delete"]
        if arguments.contains(where: { argument in erases.contains { argument.contains($0) } }) {
            return .blocked(systemReason)
        }
        if ["list", "info"].contains(arguments.first ?? "") { return .safe }
        let containers = ["apfs", "cs", "corestorage", "appleraid"]
        let lists = containers.contains(arguments.first ?? "") && arguments.dropFirst().first == "list"
        return lists ? .safe : .needsApproval
    }

    /// Readers that a flag or a script can turn into something that writes or runs a program.
    private static func assessFilter(_ program: Program) -> Verdict {
        let words = program.arguments
        let flags = words.map(\.text).filter { $0.hasPrefix("-") }
        let lowered = words.map(\.lowered)
        let verdict: Verdict
        switch program.name {
        case "find":
            let acts = [
                "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"
            ]
            verdict = lowered.contains(where: acts.contains) ? .destructive(deleteReason) : .safe
        case "fd":
            verdict =
                flags.contains { $0.hasPrefix("--exec") || shortFlag($0, holds: "xX") }
                ? .destructive(changeReason) : .safe
        case "rg":
            verdict =
                flags.contains { $0.hasPrefix("--pre") || $0.hasPrefix("--hostname-bin") }
                ? .needsApproval : .safe
        case "sort":
            if flags.contains(where: { $0.hasPrefix("--compress") }) { return .needsApproval }
            verdict =
                flags.contains { $0.hasPrefix("--o") || shortFlag($0, holds: "o") }
                ? .destructive(changeReason) : .safe
        case "say":
            verdict =
                flags.contains { $0.hasPrefix("--o") || $0.hasPrefix("-o") }
                ? .destructive(changeReason) : .safe
        case "uniq":
            // Its second file is the output; a flag's own value counts as one here, which only asks.
            verdict = words.count - flags.count > 1 ? .destructive(changeReason) : .safe
        case "sed":
            verdict = AgentScriptPolicy.assessSed(words, changes: changeReason)
        case "awk", "gawk", "mawk":
            verdict = AgentScriptPolicy.assessAwk(words, changes: changeReason)
        case "sysctl":
            verdict =
                lowered.contains { $0.contains("=") || $0.hasPrefix("-w") || $0 == "-f" }
                ? .needsApproval : .safe
        case "plutil":
            verdict = ["-p", "-lint"].contains(lowered.first ?? "") ? .safe : .needsApproval
        case "tmutil":
            let reads = ["latestbackup", "status", "destinationinfo"]
            let verb = lowered.first ?? ""
            verdict = verb.hasPrefix("list") || reads.contains(verb) ? .safe : .needsApproval
        case "lsappinfo":
            verdict = ["list", "info", "front", "find"].contains(lowered.first ?? "") ? .safe : .needsApproval
        default:
            return .needsApproval
        }
        // A flag hidden in a variable or arriving down a pipe could be any of the above.
        let hidden = program.takesPipedArguments || words.contains(where: \.expands)
        return hidden && verdict == .safe ? .needsApproval : verdict
    }

    /// Whether a short-flag cluster such as `-uo` holds one of `letters`.
    private static func shortFlag(_ flag: String, holds letters: String) -> Bool {
        !flag.hasPrefix("--") && flag.dropFirst().contains(where: letters.contains)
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
        return arguments.contains { argument in
            roots.contains(argument)
                || argument.range(of: #"^/users/[^/]+/?\*?$"#, options: .regularExpression) != nil
        }
    }

    /// A URL, an app or a document opens; a script, an installer or a profile handed to `open` runs.
    private static func runsWhenOpened(_ word: String) -> Bool {
        let suffixes = [
            ".command", ".sh", ".zsh", ".bash", ".tool", ".pkg", ".mpkg", ".terminal", ".workflow",
            ".action", ".scpt", ".jar", ".mobileconfig", ".prefpane"
        ]
        return suffixes.contains(where: word.hasSuffix) || word.hasPrefix("shortcuts:")
            || (word.hasPrefix("tinycast") && word.contains("://"))
    }

    /// Terminal runs what it is handed, and `--args` reaches switches the reader never sees.
    private static func opensIndirectly(_ arguments: [String]) -> Bool {
        if arguments.contains(where: { $0 == "--args" || $0 == "--env" }) { return true }
        let terminals = ["terminal", "terminal.app", "iterm", "iterm.app", "com.apple.terminal"]
        return arguments.contains(where: terminals.contains) && arguments.count > 2
    }

    private static let readOnly: Set<String> = [
        "ls", "pwd", "cd", "date", "cal", "whoami", "id", "uname", "sw_vers", "uptime", "df", "du",
        "which", "whereis", "type", "echo", "printf", "mdfind", "mdls", "ps", "system_profiler",
        "sleep", "wc", "true", "false", "test", "[", "hostname", "stat", "file", "vm_stat", "top",
        "pgrep", "ioreg", "lsof", "cat", "head", "tail", "grep", "egrep", "fgrep", "cut", "tr",
        "column", "jq", "basename", "dirname", "realpath", "readlink", "diff", "cmp", "comm", "nl",
        "rev", "seq", "md5", "shasum"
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
