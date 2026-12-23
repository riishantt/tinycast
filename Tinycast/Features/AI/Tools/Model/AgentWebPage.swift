import Foundation

/// Search results and page text as plain data, so the parsing is testable without a network.
enum AgentWebPage {
    struct Result: Equatable, Sendable {
        let title: String
        let url: String
        let snippet: String
    }

    static let resultLimit = 8
    static let textLimit = 12_000

    /// DuckDuckGo's HTML endpoint: free, keyless, and one request per search.
    static func searchURL(_ query: String) -> URL? {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }

    static func results(inSearchPage html: String) -> [Result] {
        var results: [Result] = []
        for chunk in html.components(separatedBy: "class=\"result__a\"").dropFirst() {
            guard let link = firstMatch(#"^\s*href="([^"]+)"[^>]*>(.*?)</a>"#, in: chunk),
                let url = destination(of: link[0])
            else { continue }
            let snippet = firstMatch(#"class="result__snippet"[^>]*>(.*?)</a>"#, in: chunk)?[0] ?? ""
            results.append(
                Result(title: text(ofFragment: link[1]), url: url, snippet: text(ofFragment: snippet)))
            if results.count == resultLimit { break }
        }
        return results
    }

    /// What the model reads: one numbered block per result.
    static func report(_ results: [Result], query: String) -> String {
        guard !results.isEmpty else { return "No results for “\(query)”." }
        return results.enumerated().map { index, result in
            "\(index + 1). \(result.title)\n\(result.url)\n\(result.snippet)"
        }
        .joined(separator: "\n\n")
    }

    /// Result links are either direct or wrapped in DuckDuckGo's redirect; ads go to `y.js`.
    static func destination(of href: String) -> String? {
        let decoded = decodeEntities(href)
        let absolute = decoded.hasPrefix("//") ? "https:" + decoded : decoded
        guard let components = URLComponents(string: absolute) else { return nil }
        if components.host?.hasSuffix("duckduckgo.com") == true {
            guard components.path == "/l/",
                let target = components.queryItems?.first(where: { $0.name == "uddg" })?.value
            else { return nil }
            return target
        }
        return components.scheme == "https" || components.scheme == "http" ? absolute : nil
    }

    // MARK: - Page text

    /// Readable text of a whole page: no head, scripts or styles, one blank line between blocks.
    static func text(ofPage html: String) -> String {
        let title = firstMatch(#"<title\b[^>]*>(.*?)</title>"#, in: html).map { text(ofFragment: $0[0]) }
        var body = html
        for element in ["head", "script", "style", "noscript", "svg", "template", "iframe"] {
            body = replacing(#"<\#(element)\b[^>]*>.*?</\#(element)>"#, in: body, with: " ")
        }
        body = replacing(#"<!--.*?-->"#, in: body, with: " ")
        body = replacing(#"<(br|/p|/div|/li|/h[1-6]|/tr|/section|/article)\b[^>]*>"#, in: body, with: "\n")
        let text = text(ofFragment: body)
        let lines = ([title ?? ""] + text.components(separatedBy: "\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: "\n")
        guard joined.count > textLimit else { return joined }
        return String(joined.prefix(textLimit)) + "\n[…cut]"
    }

    /// A fragment's text: tags dropped, entities decoded, runs of spaces folded.
    static func text(ofFragment html: String) -> String {
        let stripped = replacing("<[^>]+>", in: html, with: "")
        let decoded = decodeEntities(stripped)
        return replacing("[ \\t\\u00a0]+", in: decoded, with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'",
            "&nbsp;": " ", "&ndash;": "–", "&mdash;": "—", "&hellip;": "…"
        ]
        var result = text
        for (entity, character) in named where entity != "&amp;" {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        result = replacingNumeric(in: result)
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func replacingNumeric(in text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") else { return text }
        var result = text
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let whole = Range(match.range, in: result), let hex = Range(match.range(at: 1), in: result),
                let digits = Range(match.range(at: 2), in: result),
                let value = UInt32(result[digits], radix: result[hex].isEmpty ? 10 : 16),
                let scalar = Unicode.Scalar(value)
            else { continue }
            result.replaceSubrange(whole, with: String(Character(scalar)))
        }
        return result
    }

    // MARK: - Regular expressions

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard
            let expression = try? NSRegularExpression(
                pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
            let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        guard
            let expression = try? NSRegularExpression(
                pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive])
        else { return text }
        return expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
