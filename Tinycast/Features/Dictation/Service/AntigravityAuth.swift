import Foundation

/// A Google token for Antigravity's dictation, from a saved `agy` account it only ever reads.
/// The OAuth client lives in `configURL`, outside the repository, so no build carries the secret.
@MainActor
final class AntigravityAuth {
    nonisolated static let configURL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".config/tinycast/antigravity.json")

    /// A token with less life than this is refreshed first, so it cannot expire mid-stream.
    private nonisolated static let minimumLife: TimeInterval = 5 * 60

    private var cached: (token: String, expiry: Date)?
    private var inflight: Task<Result<Grant, DictationFailure>, Never>?

    private struct Config: Decodable {
        let clientID: String
        let clientSecret: String
        let account: String?
    }

    private struct Grant: Sendable {
        let token: String
        let expiry: Date
    }

    /// One refresh at a time; concurrent callers share it. `force` follows a rejected token.
    func token(force: Bool = false) async throws(DictationFailure) -> String {
        if !force, let cached, cached.expiry.timeIntervalSinceNow > Self.minimumLife {
            return cached.token
        }
        if force { cached = nil }
        let task = inflight ?? Task { await Self.fetch(skipSaved: force) }
        inflight = task
        let result = await task.value
        if inflight == task { inflight = nil }
        switch result {
        case .success(let grant):
            cached = (grant.token, grant.expiry)
            return grant.token
        case .failure(let failure):
            throw failure
        }
    }

    // MARK: - Files

    @concurrent
    private static func fetch(skipSaved: Bool) async -> Result<Grant, DictationFailure> {
        guard let data = try? Data(contentsOf: configURL),
            let config = try? JSONDecoder().decode(Config.self, from: data)
        else { return .failure(.notConfigured(path: configURL.path)) }
        let accountURL = accountURL(config.account ?? "4")
        guard let token = readAccount(accountURL) else {
            return .failure(.noAccount(path: accountURL.path))
        }
        // The saved access token is often still good right after `agy-save-account`.
        if !skipSaved, let access = token.access_token, let expiry = token.expiry.flatMap(parseDate),
            expiry.timeIntervalSinceNow > minimumLife
        {
            return .success(Grant(token: access, expiry: expiry))
        }
        guard let refresh = token.refresh_token, !refresh.isEmpty else { return .failure(.signedOut) }
        return await exchange(refresh, config: config)
    }

    nonisolated private static func accountURL(_ account: String) -> URL {
        if account.hasPrefix("/") { return URL(filePath: account) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini-accounts/account\(account).token")
    }

    private struct SavedToken: Decodable {
        // swiftlint:disable identifier_name
        let access_token: String?
        let refresh_token: String?
        let expiry: String?
        // swiftlint:enable identifier_name
    }

    private struct SavedAccount: Decodable {
        let token: SavedToken
    }

    /// Raw JSON, or the `go-keyring-base64:` form the keyring backend stores.
    nonisolated private static func readAccount(_ url: URL) -> SavedToken? {
        guard var text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "go-keyring-base64:"
        if text.hasPrefix(prefix),
            let decoded = Data(base64Encoded: String(text.dropFirst(prefix.count))),
            let json = String(bytes: decoded, encoding: .utf8)
        {
            text = json
        }
        return try? JSONDecoder().decode(SavedAccount.self, from: Data(text.utf8)).token
    }

    nonisolated private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    // MARK: - Network

    /// Private and cacheless, like every networked feature, so nothing lands on disk.
    nonisolated private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    private struct Granted: Decodable {
        // swiftlint:disable identifier_name
        let access_token: String
        let expires_in: Double
        // swiftlint:enable identifier_name
    }

    private struct Refused: Decodable {
        let error: String
    }

    /// Two attempts: the first request after wake often meets a network that isn't back yet.
    @concurrent
    private static func exchange(_ refresh: String, config: Config) async -> Result<Grant, DictationFailure> {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "client_secret", value: config.clientSecret),
            URLQueryItem(name: "refresh_token", value: refresh),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }
            guard let (data, response) = try? await session.data(for: request) else { continue }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let granted = try? JSONDecoder().decode(Granted.self, from: data) {
                return .success(
                    Grant(token: granted.access_token, expiry: Date(timeIntervalSinceNow: granted.expires_in)))
            }
            switch (try? JSONDecoder().decode(Refused.self, from: data))?.error {
            case "invalid_grant": return .failure(.signedOut)
            case "invalid_client":
                return .failure(.other(String(localized: "Antigravity's OAuth client changed")))
            default:
                if status >= 500 { continue }
                return .failure(.other(String(localized: "Antigravity sign-in failed (HTTP \(status))")))
            }
        }
        return .failure(.offline)
    }
}
