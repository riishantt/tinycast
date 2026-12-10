import Foundation

/// A command the model asked to run, shown in the transcript until the reader answers it.
struct AgentCommandRequest: Equatable, Sendable, Identifiable {
    let id = UUID()
    let command: String
    let reason: String
    /// Set when the command deletes, moves or stops something, so the card says so.
    let warning: String?
}

/// Runs Tinycast's own tools. Search and pages go out on a private ephemeral session; a command
/// runs only after `approve` says yes, unless it is read-only and the reader allowed those.
@MainActor
final class AgentToolRunner {
    /// Past this a command is stopped, so a model cannot leave a chat turn waiting forever.
    private nonisolated static let commandTimeout = Duration.seconds(60)
    private nonisolated static let outputLimit = 12_000
    private nonisolated static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
        + "Version/18.0 Safari/605.1.15"

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    func invoke(
        _ call: AIToolCall, tool: AgentTool, runsSafeCommandsUnasked: Bool,
        approve: @escaping @MainActor (AgentCommandRequest) async -> Bool
    ) async -> AIToolResult {
        switch tool {
        case .webSearch:
            guard let query = AgentTool.argument("query", in: call.arguments), !query.isEmpty else {
                return .failure(call.id, "Give a search query.")
            }
            return await Self.search(query, callID: call.id, session: session)
        case .fetchPage:
            guard let address = AgentTool.argument("url", in: call.arguments),
                let url = URL(string: address), url.scheme == "https" || url.scheme == "http"
            else { return .failure(call.id, "Give a full http:// or https:// address.") }
            return await Self.fetch(url, callID: call.id, session: session)
        case .runCommand:
            guard let command = AgentTool.argument("command", in: call.arguments), !command.isEmpty else {
                return .failure(call.id, "Give a command to run.")
            }
            let reason = AgentTool.argument("reason", in: call.arguments) ?? ""
            let warning: String?
            switch AgentCommandPolicy.assess(command) {
            case .blocked(let why):
                return .failure(call.id, "Blocked by Tinycast and not run. \(why)")
            case .safe where runsSafeCommandsUnasked:
                return await Self.run(command, callID: call.id)
            case .destructive(let why): warning = why
            case .safe, .needsApproval: warning = nil
            }
            let request = AgentCommandRequest(command: command, reason: reason, warning: warning)
            guard await approve(request) else {
                return .failure(call.id, "The user declined to run this command. Do not retry it.")
            }
            return await Self.run(command, callID: call.id)
        }
    }

    // MARK: - Web

    @concurrent
    private static func search(
        _ query: String, callID: String, session: URLSession
    ) async -> AIToolResult {
        guard let url = AgentWebPage.searchURL(query) else {
            return .failure(callID, "That query can't be sent.")
        }
        do {
            let html = try await page(url, session: session)
            let report = AgentWebPage.report(AgentWebPage.results(inSearchPage: html), query: query)
            return AIToolResult(callID: callID, content: report, isError: false)
        } catch {
            return .failure(callID, "The search failed: \(error.localizedDescription)")
        }
    }

    @concurrent
    private static func fetch(_ url: URL, callID: String, session: URLSession) async -> AIToolResult {
        do {
            let html = try await page(url, session: session)
            return AIToolResult(callID: callID, content: AgentWebPage.text(ofPage: html), isError: false)
        } catch {
            return .failure(callID, "The page could not be read: \(error.localizedDescription)")
        }
    }

    /// Two megabytes is a generous page; past it the text would be cut anyway.
    @concurrent
    private static func page(_ url: URL, session: URLSession) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let bytes = data.prefix(2_000_000)
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - Commands

    /// The reader's login shell, so Homebrew's tools and their PATH are found as in Terminal.
    @concurrent
    private static func run(_ command: String, callID: String) async -> AIToolResult {
        let shell = ShellCommandRunner.stream(command, loadingShellEnvironment: true)
        let outcome = await withTaskCancellationHandler {
            await collect(shell)
        } onCancel: {
            shell.stop()
        }
        let output = AgentCommandOutput.clean(outcome.output, limit: outputLimit)
        switch outcome.termination {
        case nil:
            return .failure(callID, "Stopped after 60 seconds.\n\(output)")
        case .launchFailed(let reason)?:
            return .failure(callID, "The command could not start: \(reason)")
        case .stopped?:
            return .failure(callID, "The command was stopped.\n\(output)")
        case .exited(let status)?:
            let body = output.isEmpty ? "(no output)" : output
            return AIToolResult(
                callID: callID, content: "Exit status \(status)\n\(body)", isError: status != 0)
        }
    }

    private struct Outcome: Sendable {
        var output = ""
        var termination: ShellCommandTermination?
    }

    /// Output and the exit status, or no status when the command outlived the timeout.
    @concurrent
    private static func collect(_ shell: ShellCommandSession) async -> Outcome {
        await withTaskGroup(of: Outcome?.self) { group in
            group.addTask {
                var outcome = Outcome()
                for await event in shell.events {
                    switch event {
                    case .output(let text):
                        if outcome.output.count < outputLimit * 2 { outcome.output += text }
                    case .finished(let result):
                        outcome.termination = result.termination
                    }
                }
                return outcome
            }
            group.addTask {
                try? await Task.sleep(for: commandTimeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            guard let first else {
                shell.stop()
                return Outcome()
            }
            return first
        }
    }
}
