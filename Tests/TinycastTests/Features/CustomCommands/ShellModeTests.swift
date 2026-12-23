import Testing

@testable import Tinycast

extension CustomCommandsSuite {
    @MainActor
    @Suite("Shell Mode")
    struct ShellModeTests {
        private final class Runner: ShellCommandRunning {
            var recentShellCommands: [String] = []
            var ran: [String] = []
            func runShellCommand(_ text: String) { ran.append(text) }
        }

        private let palette = PaletteState()
        private let runner = Runner()

        private func type(_ text: String, over old: String = "") -> Bool {
            palette.query = text
            return palette.enterShellMode(from: old)
        }

        // MARK: Entering and leaving

        @Test func anExclamationMarkInAnEmptyLauncherEntersWithoutIt() {
            #expect(type("!"))
            #expect(palette.mode == .shell)
            #expect(palette.query.isEmpty)
            #expect(palette.canGoBack)
        }

        @Test func aLinePastedWithTheMarkKeepsTheCommand() {
            #expect(type("!ls -la"))
            #expect(palette.query == "ls -la")
        }

        @Test func theMarkOnlyCountsLeadingAnEmptyLauncher() {
            #expect(!type("hello!", over: "hello"))
            #expect(!type("!x", over: "x"))
            #expect(!type("hello"))
            #expect(palette.mode == .launcher)
            palette.push(mode: .clipboard)
            #expect(!type("!"))
            #expect(palette.mode == .clipboard)
        }

        @Test func escapeOnAnEmptyFieldReturnsToAnEmptyLauncher() {
            _ = type("!")
            let escape = PaletteEscapeAction.resolve(
                menuOpen: false, menuQuery: "", argumentFocused: false, query: palette.query,
                canGoBack: palette.canGoBack, behavior: .navigateBackOrClose)
            #expect(escape == .goBack)
            #expect(palette.pop())
            #expect(palette.mode == .launcher)
            #expect(palette.query.isEmpty)
        }

        // MARK: Running

        @Test func returnRunsTheTypedLineAheadOfRecentOnes() {
            _ = type("!")
            runner.recentShellCommands = ["git status", "ls"]
            palette.query = " git "
            let screen = ShellScreen(runner: runner, vm: palette)
            #expect(screen.rows.map(\.command) == ["git", "git status"])
            screen.activate(at: 0)
            screen.activate(at: 1)
            #expect(runner.ran == ["git", "git status"])
        }

        @Test func anEmptyFieldOffersRecentLinesAndRunsNothingWithoutThem() {
            _ = type("!")
            let empty = ShellScreen(runner: runner, vm: palette)
            #expect(!empty.hasPrimaryAction(at: 0))
            empty.activate(at: 0)
            #expect(runner.ran.isEmpty)
            runner.recentShellCommands = ["ls"]
            ShellScreen(runner: runner, vm: palette).activate(at: 0)
            #expect(runner.ran == ["ls"])
        }

        @Test func aRepeatedLineMovesToTheFront() {
            #expect(ShellHistory.adding("b", to: ["a", "b"]) == ["b", "a"])
            let full = (0..<ShellHistory.limit).map(String.init)
            #expect(ShellHistory.adding("new", to: full).count == ShellHistory.limit)
        }
    }
}
