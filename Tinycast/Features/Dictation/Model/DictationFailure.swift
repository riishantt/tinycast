import Foundation

/// Why a dictation produced no text, so the message names the fix instead of failing silently.
enum DictationFailure: Error, Equatable, LocalizedError {
    /// The OAuth client file is missing: the secret is never compiled into the app.
    case notConfigured(path: String)
    case noAccount(path: String)
    case signedOut
    case notEligible
    /// Over the account's cap; `resetIn` is the server's own countdown when it gave one.
    case quota(resetIn: TimeInterval?)
    case offline
    case timedOut
    case other(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured(let path):
            String(localized: "Dictation needs the Antigravity sign-in file at \(path)")
        case .noAccount(let path):
            String(localized: "No saved Antigravity account at \(path)")
        case .signedOut: String(localized: "The Antigravity sign-in expired. Save the account again.")
        case .notEligible: String(localized: "This Antigravity account can't use dictation")
        case .quota(let resetIn?):
            String(localized: "Antigravity's dictation limit is reached. It resets in \(Self.duration(resetIn)).")
        case .quota: String(localized: "Antigravity's dictation limit is reached")
        case .offline: String(localized: "No connection to Antigravity")
        case .timedOut: String(localized: "Dictation timed out")
        case .other(let detail): detail.isEmpty ? String(localized: "Dictation failed") : detail
        }
    }

    /// Worth one automatic retry with the audio already captured.
    var isTransient: Bool { self == .signedOut || self == .offline }

    /// Unambiguous codes win; the detail text only settles the rest.
    static func from(grpcStatus code: Int, detail: String) -> DictationFailure {
        switch code {
        case 16: return .signedOut
        case 14, 4: return .offline
        default: break
        }
        let text = detail.lowercased()
        if ["not available for", "business", "enterprise", "entitle", "permission"].contains(
            where: text.contains)
        {
            return .notEligible
        }
        if ["quota", "limit", "exhaust"].contains(where: text.contains) {
            return .quota(resetIn: resetDelay(text))
        }
        switch code {
        case 7: return .notEligible
        case 8: return .quota(resetIn: resetDelay(text))
        default: return .other(detail)
        }
    }

    /// The wait in "…Your quota will reset after 1m14s." (also "48s", "9m42s", "1h2m").
    static func resetDelay(_ detail: String) -> TimeInterval? {
        guard let range = detail.range(of: #"reset after (?:[0-9.]+[hms])+"#, options: .regularExpression)
        else { return nil }
        var total: TimeInterval = 0
        var number = ""
        for character in detail[range].dropFirst("reset after ".count) {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            guard let value = Double(number) else { return nil }
            switch character {
            case "h": total += value * 3600
            case "m": total += value * 60
            default: total += value
            }
            number = ""
        }
        return number.isEmpty && total > 0 ? total : nil
    }

    static func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds.rounded(.up)).formatted(.units(allowed: [.hours, .minutes, .seconds]))
    }
}
