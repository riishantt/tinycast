import Foundation

/// Tinycast's own tools, offered beside MCP's: free web search for any model that calls tools,
/// and, only when Settings allows it, this Mac's shell behind the reader's approval.
enum AgentTool: String, CaseIterable, Sendable {
    case webSearch = "tinycast_web_search"
    case fetchPage = "tinycast_fetch_page"
    case runCommand = "tinycast_run_command"

    static let origin = "Tinycast"
    static let webTools: [AgentTool] = [.webSearch, .fetchPage]

    var definition: AITool {
        AITool(
            name: rawValue, description: summary, parameters: parameters, origin: Self.origin,
            title: title)
    }

    private var title: String {
        switch self {
        case .webSearch: String(localized: "Web Search")
        case .fetchPage: String(localized: "Read Page")
        case .runCommand: String(localized: "Run Command")
        }
    }

    private var summary: String {
        switch self {
        case .webSearch:
            """
            Search the web for current information. Returns up to eight results, each with a title, \
            URL and snippet. Read a promising result with tinycast_fetch_page before relying on it, \
            and link the pages you use in your answer.
            """
        case .fetchPage:
            """
            Fetch a web page over HTTPS and return its readable text, cut to about 12,000 characters. \
            Use it to read a search result or a link the user gave.
            """
        case .runCommand:
            """
            Run one shell command on the user's Mac (macOS, zsh, starting in the home folder) and \
            return its output. The user approves commands in the chat before they run, unless they let \
            reading, searching and opening apps run unasked, and may decline. Open an app with \
            `open -a "App Name"` and a website in the default browser with \
            `open "https://…"`. Commands that shut down, restart, sleep or log out the Mac, use sudo, \
            or erase a disk are blocked. Deleting or moving files always needs the user's approval. \
            A command is stopped after 60 seconds, so never start an interactive program.
            """
        }
    }

    private var parameters: JSONValue {
        func schema(_ properties: [String: String], required: [String]) -> JSONValue {
            let fields = properties.mapValues { description -> JSONValue in
                .object(["type": .string("string"), "description": .string(description)])
            }
            return .object([
                "type": .string("object"),
                "properties": .object(fields),
                "required": .array(required.map(JSONValue.string))
            ])
        }
        switch self {
        case .webSearch:
            return schema(["query": "What to search for"], required: ["query"])
        case .fetchPage:
            return schema(["url": "The page's full https:// address"], required: ["url"])
        case .runCommand:
            return schema(
                [
                    "command": "The command line to run",
                    "reason": "One short sentence, shown to the user, saying why this command runs"
                ],
                required: ["command", "reason"])
        }
    }

    /// A call's arguments, which arrive as raw JSON text only this side parses.
    static func argument(_ name: String, in arguments: String) -> String? {
        JSONValue(data: Data(arguments.utf8))?.objectValue?[name]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
