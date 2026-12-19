import CryptoKit
import Foundation

/// MyAnimeList OAuth 2.0 PKCE tracker (inspired by Aidoku's `MyAnimeListTracker`).
///
/// Register an app at https://myanimelist.net/apiconfig with redirect URI
/// `animetail://mal-auth`, then paste your Client ID below.
actor MyAnimeListTracker {
    static let shared = MyAnimeListTracker()

    static let clientId = "PASTE_YOUR_MAL_CLIENT_ID"
    static let placeholderClientId = "PASTE_YOUR_MAL_CLIENT_ID"
    static var hasClientId: Bool { clientId != placeholderClientId }

    static let callbackScheme = "anitail"
    static let redirectURI = "anitail://mal-auth"

    private static let authBase = "https://myanimelist.net/v1/oauth2"
    private static let apiBase = "https://api.myanimelist.net/v2"

    private enum Keys {
        static let accessToken = "Tracker.mal.accessToken"
        static let refreshToken = "Tracker.mal.refreshToken"
    }

    private var pendingCodeVerifier: String?

    nonisolated var isLoggedIn: Bool {
        UserDefaults.standard.string(forKey: Keys.accessToken) != nil
    }

    nonisolated var storedToken: String? {
        UserDefaults.standard.string(forKey: Keys.accessToken)
    }

    // MARK: - OAuth 2.0 PKCE (plain method, required by MAL)

    func authenticationURL() -> URL {
        let verifier = Self.generateCodeVerifier()
        pendingCodeVerifier = verifier

        var components = URLComponents(string: "\(Self.authBase)/authorize")!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: Self.clientId),
            URLQueryItem(name: "code_challenge", value: verifier),
            URLQueryItem(name: "code_challenge_method", value: "plain"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
        ]
        return components.url!
    }

    func handleCallback(url: URL) async throws {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let code = components?.queryItems?.first(where: { $0.name == "code" })?.value,
              !code.isEmpty,
              let verifier = pendingCodeVerifier
        else {
            throw TrackingError.invalidCallback
        }

        var request = URLRequest(url: URL(string: "\(Self.authBase)/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var bodyComponents = URLComponents()
        bodyComponents.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientId),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
        ]
        request.httpBody = bodyComponents.query?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AniListError.http(http.statusCode)
        }
        let tokenResponse = try JSONDecoder().decode(TokenResponse.self, from: data)
        UserDefaults.standard.set(tokenResponse.access_token, forKey: Keys.accessToken)
        if let refresh = tokenResponse.refresh_token {
            UserDefaults.standard.set(refresh, forKey: Keys.refreshToken)
        }
        pendingCodeVerifier = nil
    }

    func logout() {
        UserDefaults.standard.removeObject(forKey: Keys.accessToken)
        UserDefaults.standard.removeObject(forKey: Keys.refreshToken)
    }

    // MARK: - API

    func username() async throws -> String? {
        let data = try await send(path: "/users/@me", method: "GET")
        return try JSONDecoder().decode(UserResponse.self, from: data).name
    }

    /// Searches MAL by title to match an AniList catalog show, then updates
    /// the user's MAL list status and episode count.
    func sync(title: String, status: WatchStatus, episodesWatched: Int) async throws {
        guard let malId = try await findAnimeId(matching: title) else { return }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "status", value: status.malValue),
            URLQueryItem(name: "num_watched_episodes", value: String(episodesWatched)),
        ]
        _ = try await send(
            path: "/anime/\(malId)/my_list_status",
            method: "PATCH",
            formBody: form.query
        )
    }

    private func findAnimeId(matching title: String) async throws -> Int? {
        var components = URLComponents(string: "\(Self.apiBase)/anime")!
        components.queryItems = [
            URLQueryItem(name: "q", value: String(title.prefix(64))),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = components.url else { return nil }
        let data = try await send(url: url, method: "GET")
        return try JSONDecoder().decode(SearchResponse.self, from: data).data.first?.node.id
    }

    // MARK: - Networking

    private func send(path: String, method: String, formBody: String? = nil) async throws -> Data {
        guard let url = URL(string: "\(Self.apiBase)\(path)") else {
            throw TrackingError.invalidCallback
        }
        return try await send(url: url, method: method, formBody: formBody)
    }

    private func send(url: URL, method: String, formBody: String? = nil) async throws -> Data {
        guard let token = storedToken else {
            throw TrackingError.notSignedIn
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 25
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let formBody {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = formBody.data(using: .utf8)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            switch http.statusCode {
            case 200..<300:
                break
            case 401, 403:
                throw TrackingError.tokenExpired
            default:
                throw AniListError.http(http.statusCode)
            }
        }
        return data
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
    }

    private struct UserResponse: Decodable {
        let name: String?
    }

    private struct SearchResponse: Decodable {
        struct Item: Decodable {
            struct Node: Decodable {
                let id: Int
            }
            let node: Node
        }
        let data: [Item]
    }
}

extension WatchStatus {
    var malValue: String {
        switch self {
        case .planning: return "plan_to_watch"
        case .watching: return "watching"
        case .completed: return "completed"
        case .paused: return "on_hold"
        case .dropped: return "dropped"
        }
    }
}
