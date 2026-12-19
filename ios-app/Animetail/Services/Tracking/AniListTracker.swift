import Foundation

/// Errors surfaced by the AniList tracking flow.
enum TrackingError: LocalizedError {
    case notSignedIn
    case tokenExpired
    case invalidCallback
    case graphQL(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Sign in to AniList first (Settings → AniList account)."
        case .tokenExpired:
            return "Your AniList session expired — sign in again in Settings."
        case .invalidCallback:
            return "AniList didn't return an access token. Try signing in again."
        case .graphQL(let message):
            return message
        }
    }
}

/// AniList OAuth + tracking for the built-in catalog.
///
/// Animetail's anime ids *are* AniList media ids, so tracking skips the
/// title-matching step other trackers need: we push `SaveMediaListEntry`
/// straight to the media id. Sign-in mirrors Aidoku's proven implicit-grant
/// flow — `ASWebAuthenticationSession` opens AniList's authorize page, and
/// the redirect back to `animetail://anilist-auth#access_token=…` carries the
/// token in the URL fragment.
///
/// The token lives in UserDefaults under `Tracker.anilist.token` (the same
/// key scheme Aidoku uses for its tracker tokens).
actor AniListTracker {
    static let shared = AniListTracker()

    // MARK: - Client registration (required before sign-in works)
    //
    // Create an application at https://anilist.co/settings/developer with the
    // redirect URI `animetail://anilist-auth`, then replace the placeholder
    // below with your Client ID. Aidoku's public client id is deliberately
    // not reused. Until this is set, the Settings sign-in button stays
    // disabled and the README explains the steps.
    static let clientId = "PASTE_YOUR_ANILIST_CLIENT_ID"
    static let placeholderClientId = "PASTE_YOUR_ANILIST_CLIENT_ID"

    /// `true` once a real client id has been pasted in above.
    static var hasClientId: Bool { clientId != placeholderClientId }

    /// URL scheme registered in Info.plist for the OAuth redirect.
    static let callbackScheme = "anitail"

    private static let endpoint = URL(string: "https://graphql.anilist.co")!

    private enum Keys {
        static let token = "Tracker.anilist.token"
    }

    // MARK: - Session state

    nonisolated var isLoggedIn: Bool {
        UserDefaults.standard.string(forKey: Keys.token) != nil
    }

    nonisolated var storedToken: String? {
        UserDefaults.standard.string(forKey: Keys.token)
    }

    // MARK: - OAuth (implicit grant)

    /// The URL to hand to `ASWebAuthenticationSession`.
    nonisolated func authenticationURL() -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "anilist.co"
        components.path = "/api/v2/oauth/authorize"
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientId),
            URLQueryItem(name: "response_type", value: "token"),
        ]
        return components.url!
    }

    /// Scrapes the access token out of the OAuth callback URL's fragment.
    func handleCallback(url: URL) throws {
        var components = URLComponents(string: url.absoluteString)
        // The token arrives after the "#" ("#access_token=…"); URLComponents
        // only surfaces it as query items once the fragment is reassigned
        // to `query`, which is exactly what Aidoku's tracker does.
        components?.query = url.fragment
        guard let token = components?.queryItems?
            .first(where: { $0.name == "access_token" })?.value,
            !token.isEmpty
        else {
            throw TrackingError.invalidCallback
        }
        UserDefaults.standard.set(token, forKey: Keys.token)
    }

    func logout() {
        UserDefaults.standard.removeObject(forKey: Keys.token)
    }

    // MARK: - Tracking

    /// Creates or updates the user's AniList media list entry for a show.
    func save(_ entry: LibraryEntry) async throws {
        let query = """
        mutation SaveMediaListEntry($mediaId: Int!, $status: MediaListStatus, $progress: Int) {
          SaveMediaListEntry(mediaId: $mediaId, status: $status, progress: $progress) {
            id
          }
        }
        """
        _ = try await execute(
            query,
            variables: SaveVariables(
                mediaId: entry.animeId,
                status: entry.status.anilistValue,
                progress: entry.episodesWatched
            )
        )
    }

    /// The signed-in user's AniList display name and numeric id.
    func viewer() async throws -> (id: Int, name: String)? {
        let data = try await execute("query Viewer { Viewer { id name } }", variables: NoVariables())
        let decoded = try JSONDecoder().decode(GQLDataEnvelope<ViewerResponse>.self, from: data)
        guard let viewer = decoded.data?.viewer, let id = viewer.id, let name = viewer.name else {
            return nil
        }
        return (id, name)
    }

    /// The signed-in user's AniList display name.
    func username() async throws -> String? {
        try await viewer()?.name
    }

    /// Pulls the signed-in user's AniList anime list for two-way/import sync.
    func fetchUserList() async throws -> [RemoteMediaListEntry] {
        guard let user = try await viewer() else {
            throw TrackingError.notSignedIn
        }
        let query = """
        query UserAnimeList($userId: Int!) {
          MediaListCollection(userId: $userId, type: ANIME) {
            lists {
              entries {
                status
                progress
                media {
                  id
                  episodes
                  title { romaji english native }
                  coverImage { extraLarge large }
                }
              }
            }
          }
        }
        """
        let data = try await execute(query, variables: UserIdVariables(userId: user.id))
        let decoded = try JSONDecoder().decode(GQLDataEnvelope<MediaListCollectionResponse>.self, from: data)
        let lists = decoded.data?.collection?.lists ?? []
        return lists.flatMap { list in
            (list.entries ?? []).compactMap { entry -> RemoteMediaListEntry? in
                guard let media = entry.media else { return nil }
                let title = [media.title?.english, media.title?.romaji, media.title?.native]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first(where: { !$0.isEmpty }) ?? "Untitled"
                let cover = (media.coverImage?.extraLarge ?? media.coverImage?.large).flatMap { URL(string: $0) }
                return RemoteMediaListEntry(
                    animeId: media.id,
                    title: title,
                    coverImageURL: cover,
                    totalEpisodes: media.episodes,
                    status: WatchStatus.fromAniList(entry.status),
                    episodesWatched: entry.progress ?? 0
                )
            }
        }
    }

    // MARK: - GraphQL plumbing

    struct RemoteMediaListEntry: Sendable {
        let animeId: Int
        let title: String
        let coverImageURL: URL?
        let totalEpisodes: Int?
        let status: WatchStatus
        let episodesWatched: Int
    }

    private struct NoVariables: Encodable {}

    private struct UserIdVariables: Encodable {
        let userId: Int
    }

    private struct SaveVariables: Encodable {
        let mediaId: Int
        let status: String
        let progress: Int
    }

    private struct GQLDataEnvelope<Payload: Decodable>: Decodable {
        let data: Payload?
    }

    /// AniList names the top-level response field `Viewer` (capital V).
    private struct ViewerResponse: Decodable {
        struct Viewer: Decodable {
            let id: Int?
            let name: String?
        }
        let viewer: Viewer?
        enum CodingKeys: String, CodingKey {
            case viewer = "Viewer"
        }
    }

    private struct MediaListCollectionResponse: Decodable {
        struct Collection: Decodable {
            struct MediaList: Decodable {
                struct Entry: Decodable {
                    struct Media: Decodable {
                        struct Title: Decodable {
                            let romaji: String?
                            let english: String?
                            let native: String?
                        }
                        struct Cover: Decodable {
                            let extraLarge: String?
                            let large: String?
                        }
                        let id: Int
                        let episodes: Int?
                        let title: Title?
                        let coverImage: Cover?
                    }
                    let status: String?
                    let progress: Int?
                    let media: Media?
                }
                let entries: [Entry]?
            }
            let lists: [MediaList]?
        }
        let collection: Collection?
        enum CodingKeys: String, CodingKey {
            case collection = "MediaListCollection"
        }
    }

    private struct GQLBody<Variables: Encodable>: Encodable {
        let query: String
        let variables: Variables
    }

    private struct GraphQLErrorEnvelope: Decodable {
        struct Message: Decodable {
            let message: String
        }
        let errors: [Message]?
    }

    /// POSTs a GraphQL request with the bearer token attached; returns the
    /// raw response body after checking the HTTP status and GraphQL errors.
    private func execute<Variables: Encodable>(_ query: String, variables: Variables) async throws -> Data {
        guard let token = storedToken else {
            throw TrackingError.notSignedIn
        }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Animetail-iOS/0.2", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(GQLBody(query: query, variables: variables))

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
        if let envelope = try? JSONDecoder().decode(GraphQLErrorEnvelope.self, from: data),
           let errors = envelope.errors, !errors.isEmpty {
            throw TrackingError.graphQL(errors.map(\.message).joined(separator: "\n"))
        }
        return data
    }
}

extension WatchStatus {
    /// Maps an AniList `MediaListStatus` string back to `WatchStatus`.
    static func fromAniList(_ value: String?) -> WatchStatus {
        switch value?.uppercased() {
        case "CURRENT", "REPEATING": return .watching
        case "COMPLETED": return .completed
        case "PAUSED": return .paused
        case "DROPPED": return .dropped
        default: return .planning
        }
    }
}

extension WatchStatus {
    /// AniList's `MediaListStatus` enum value for this library status.
    var anilistValue: String {
        switch self {
        case .planning: return "PLANNING"
        case .watching: return "CURRENT"
        case .completed: return "COMPLETED"
        case .paused: return "PAUSED"
        case .dropped: return "DROPPED"
        }
    }
}