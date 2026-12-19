import Foundation

enum AniListError: LocalizedError {
    case http(Int)
    case graphQLError(String)

    var errorDescription: String? {
        switch self {
        case .http(let code):
            return "AniList responded with HTTP \(code)."
        case .graphQLError(let message):
            return message
        }
    }
}

/// Minimal client for AniList's public GraphQL API (https://graphql.anilist.co).
///
/// No API key or account is required for the queries used here, which keeps
/// the iOS rewrite dependency-free. Later milestones may add authenticated
/// tracking queries or additional catalog providers.
struct AniListClient {
    static let shared = AniListClient()

    private let endpoint = URL(string: "https://graphql.anilist.co")!
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Queries

    private static let mediaFragment = """
    fragment MediaFields on Media {
      id
      title { romaji english native }
      description(asHtml: false)
      coverImage { extraLarge large color }
      bannerImage
      episodes
      status
      format
      season
      seasonYear
      averageScore
      popularity
      genres
      isAdult
      nextAiringEpisode { episode airingAt }
      streamingEpisodes { title thumbnail url site }
    }
    """

    private static let trendingQuery = """
    query Trending($page: Int, $perPage: Int) {
      Page(page: $page, perPage: $perPage) {
        media(sort: TRENDING_DESC, type: ANIME, isAdult: false) {
          ...MediaFields
        }
      }
    }
    \(mediaFragment)
    """

    private static let seasonQuery = """
    query Season($season: MediaSeason, $seasonYear: Int, $page: Int, $perPage: Int) {
      Page(page: $page, perPage: $perPage) {
        media(season: $season, seasonYear: $seasonYear, type: ANIME, isAdult: false, sort: POPULARITY_DESC) {
          ...MediaFields
        }
      }
    }
    \(mediaFragment)
    """

    private static let searchQuery = """
    query Search($search: String, $genreIn: [String], $formatIn: [MediaFormat], $status: MediaStatus, $sort: [MediaSort], $page: Int, $perPage: Int) {
      Page(page: $page, perPage: $perPage) {
        media(search: $search, genre_in: $genreIn, format_in: $formatIn, status: $status, sort: $sort, type: ANIME, isAdult: false) {
          ...MediaFields
        }
      }
    }
    \(mediaFragment)
    """

    private static let detailQuery = """
    query Detail($id: Int) {
      Media(id: $id, type: ANIME) {
        ...MediaFields
      }
    }
    \(mediaFragment)
    """

    // MARK: - Public API

    func trending(page: Int = 1, perPage: Int = 20) async throws -> [Anime] {
        let response: PageResponse = try await send(
            Self.trendingQuery,
            variables: PageVariables(page: page, perPage: perPage)
        )
        return response.page.media.map(map)
    }

    /// Popular anime airing in the current season (AniList season buckets).
    func currentSeason(page: Int = 1, perPage: Int = 20) async throws -> [Anime] {
        let year = Calendar.current.component(.year, from: Date())
        let response: PageResponse = try await send(
            Self.seasonQuery,
            variables: SeasonVariables(season: currentSeasonName(), seasonYear: year, page: page, perPage: perPage)
        )
        return response.page.media.map(map)
    }

    func search(
        _ query: String,
        filters: SearchFilters = SearchFilters(),
        page: Int = 1,
        perPage: Int = 20
    ) async throws -> [Anime] {
        let response: PageResponse = try await send(
            Self.searchQuery,
            variables: SearchVariables(
                search: query.isEmpty ? nil : query,
                genreIn: filters.genres.isEmpty ? nil : filters.genres,
                formatIn: filters.format.map { [$0] },
                status: filters.status,
                sort: filters.sort.map { [$0] },
                page: page,
                perPage: perPage
            )
        )
        return response.page.media.map(map)
    }

    func detail(id: Int) async throws -> Anime {
        let response: DetailResponse = try await send(Self.detailQuery, variables: DetailVariables(id: id))
        guard let media = response.media else {
            throw AniListError.graphQLError("That anime could not be found on AniList.")
        }
        return map(media)
    }

    // MARK: - Plumbing

    private struct PageVariables: Encodable {
        let page: Int
        let perPage: Int
    }

    private struct SeasonVariables: Encodable {
        let season: String
        let seasonYear: Int
        let page: Int
        let perPage: Int
    }

    /// Hand-written encoding so absent filters are *omitted* from the
    /// variables object rather than sent as JSON `null` (AniList is stricter
    /// about null enum-list variables than the spec requires).
    private struct SearchVariables: Encodable {
        let search: String?
        let genreIn: [String]?
        let formatIn: [String]?
        let status: String?
        let sort: [String]?
        let page: Int
        let perPage: Int

        enum CodingKeys: String, CodingKey {
            case search
            case genreIn
            case formatIn
            case status
            case sort
            case page
            case perPage
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(search, forKey: .search)
            try container.encodeIfPresent(genreIn, forKey: .genreIn)
            try container.encodeIfPresent(formatIn, forKey: .formatIn)
            try container.encodeIfPresent(status, forKey: .status)
            try container.encodeIfPresent(sort, forKey: .sort)
            try container.encode(page, forKey: .page)
            try container.encode(perPage, forKey: .perPage)
        }
    }

    private struct DetailVariables: Encodable {
        let id: Int
    }

    private struct GQLRequest<Variables: Encodable>: Encodable {
        let query: String
        let variables: Variables
    }

    private struct GQLError: Decodable {
        let message: String
    }

    private struct GQLResponse<Data: Decodable>: Decodable {
        let data: Data?
        let errors: [GQLError]?
    }

    /// AniList names the top-level field `Page` (capital P).
    private struct PageResponse: Decodable {
        let page: PageData
        enum CodingKeys: String, CodingKey {
            case page = "Page"
        }
        struct PageData: Decodable {
            let media: [MediaDTO]
        }
    }

    /// …and `Media` for single-item queries.
    private struct DetailResponse: Decodable {
        let media: MediaDTO?
        enum CodingKeys: String, CodingKey {
            case media = "Media"
        }
    }

    private func send<Data: Decodable>(
        _ query: String,
        variables: some Encodable
    ) async throws -> Data {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Animetail-iOS/0.1", forHTTPHeaderField: "User-Agent")
        let body = try JSONEncoder().encode(GQLRequest(query: query, variables: variables))
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AniListError.http(http.statusCode)
        }
        let decoded = try JSONDecoder().decode(GQLResponse<Data>.self, from: data)
        if let errors = decoded.errors, !errors.isEmpty {
            throw AniListError.graphQLError(errors.map(\.message).joined(separator: "\n"))
        }
        guard let payload = decoded.data else {
            throw AniListError.graphQLError("AniList returned an empty response.")
        }
        return payload
    }

    /// AniList buckets years into WINTER/SUMMER/FALL; January counts as winter
    /// of the current year, which matches how AniList lists airing shows.
    private func currentSeasonName(calendar: Calendar = .current) -> String {
        let month = calendar.component(.month, from: Date())
        switch month {
        case 1...3: return "WINTER"
        case 4...6: return "SPRING"
        case 7...9: return "SUMMER"
        default: return "FALL"
        }
    }

    // MARK: - DTO mapping

    private struct MediaDTO: Decodable {
        struct Title: Decodable {
            let romaji: String?
            let english: String?
            let native: String?
        }
        struct Cover: Decodable {
            let extraLarge: String?
            let large: String?
            let color: String?
        }
        struct Airing: Decodable {
            let episode: Int?
            let airingAt: Int?
        }
        struct Episode: Decodable {
            let id: Int?
            let title: String?
            let thumbnail: String?
            let url: String?
            let site: String?
        }

        let id: Int
        let title: Title?
        let description: String?
        let coverImage: Cover?
        let bannerImage: String?
        let episodes: Int?
        let status: String?
        let format: String?
        let season: String?
        let seasonYear: Int?
        let averageScore: Int?
        let popularity: Int?
        let genres: [String]?
        let isAdult: Bool?
        let nextAiringEpisode: Airing?
        let streamingEpisodes: [Episode]?
    }

    private func map(_ dto: MediaDTO) -> Anime {
        Anime(
            id: dto.id,
            title: firstNonEmpty(dto.title?.english, dto.title?.romaji, dto.title?.native) ?? "Untitled",
            romajiTitle: dto.title?.romaji ?? "",
            nativeTitle: nonEmpty(dto.title?.native),
            descriptionText: nonEmpty(dto.description),
            coverImageURL: url(from: dto.coverImage?.extraLarge ?? dto.coverImage?.large),
            bannerImageURL: url(from: dto.bannerImage),
            color: nonEmpty(dto.coverImage?.color),
            episodes: dto.episodes,
            status: dto.status,
            format: dto.format,
            season: dto.season,
            year: dto.seasonYear,
            averageScore: dto.averageScore,
            popularity: dto.popularity,
            genres: dto.genres ?? [],
            isAdult: dto.isAdult ?? false,
            nextAiringEpisode: dto.nextAiringEpisode?.episode,
            nextAiringAt: dto.nextAiringEpisode?.airingAt.map {
                Date(timeIntervalSince1970: TimeInterval($0))
            },
            streamingEpisodes: (dto.streamingEpisodes ?? []).enumerated().map { index, episode in
                StreamingEpisode(
                    id: episode.id ?? index,
                    title: episode.title ?? "Episode \(index + 1)",
                    thumbnailURL: url(from: episode.thumbnail),
                    url: url(from: episode.url),
                    site: nonEmpty(episode.site)
                )
            }
        )
    }

    private func nonEmpty(_ string: String?) -> String? {
        guard let string else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func firstNonEmpty(_ candidates: String?...) -> String? {
        for candidate in candidates {
            if let value = nonEmpty(candidate) {
                return value
            }
        }
        return nil
    }

    private func url(from string: String?) -> URL? {
        guard let string, !string.isEmpty else { return nil }
        return URL(string: string)
    }
}