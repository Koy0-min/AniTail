import Foundation

/// A single anime entry as surfaced by the catalog (AniList for now).
///
/// This mirrors the shape of the data the Android app's catalog sources expose,
/// so later milestones can swap in other providers without touching the views.
struct Anime: Identifiable, Hashable {
    let id: Int
    var title: String
    var romajiTitle: String
    var nativeTitle: String?
    var descriptionText: String?
    var coverImageURL: URL?
    var bannerImageURL: URL?
    /// AniList's per-anime accent color, as a hex string (e.g. "818cf8").
    var color: String?
    var episodes: Int?
    /// Raw catalog status, e.g. RELEASING / FINISHED.
    var status: String?
    /// Raw catalog format, e.g. TV / MOVIE.
    var format: String?
    /// Raw catalog season, e.g. WINTER.
    var season: String?
    var year: Int?
    var averageScore: Int?
    var popularity: Int?
    var genres: [String]
    var isAdult: Bool
    var nextAiringEpisode: Int?
    var nextAiringAt: Date?
    var streamingEpisodes: [StreamingEpisode]

    init(
        id: Int,
        title: String,
        romajiTitle: String = "",
        nativeTitle: String? = nil,
        descriptionText: String? = nil,
        coverImageURL: URL? = nil,
        bannerImageURL: URL? = nil,
        color: String? = nil,
        episodes: Int? = nil,
        status: String? = nil,
        format: String? = nil,
        season: String? = nil,
        year: Int? = nil,
        averageScore: Int? = nil,
        popularity: Int? = nil,
        genres: [String] = [],
        isAdult: Bool = false,
        nextAiringEpisode: Int? = nil,
        nextAiringAt: Date? = nil,
        streamingEpisodes: [StreamingEpisode] = []
    ) {
        self.id = id
        self.title = title
        self.romajiTitle = romajiTitle
        self.nativeTitle = nativeTitle
        self.descriptionText = descriptionText
        self.coverImageURL = coverImageURL
        self.bannerImageURL = bannerImageURL
        self.color = color
        self.episodes = episodes
        self.status = status
        self.format = format
        self.season = season
        self.year = year
        self.averageScore = averageScore
        self.popularity = popularity
        self.genres = genres
        self.isAdult = isAdult
        self.nextAiringEpisode = nextAiringEpisode
        self.nextAiringAt = nextAiringAt
        self.streamingEpisodes = streamingEpisodes
    }
}

struct StreamingEpisode: Identifiable, Hashable {
    let id: Int
    let title: String
    let thumbnailURL: URL?
    let url: URL?
    let site: String?
}

extension Anime {
    var statusLabel: String? {
        switch status?.uppercased() {
        case "FINISHED": return "Finished"
        case "RELEASING": return "Releasing"
        case "NOT_YET_RELEASED": return "Not yet released"
        case "CANCELLED": return "Cancelled"
        case "HIATUS": return "Hiatus"
        default: return status
        }
    }

    var formatLabel: String? {
        switch format?.uppercased() {
        case "TV": return "TV"
        case "TV_SHORT": return "TV Short"
        case "MOVIE": return "Movie"
        case "OVA": return "OVA"
        case "ONA": return "ONA"
        case "SPECIAL": return "Special"
        case "MUSIC": return "Music"
        default: return format
        }
    }

    var seasonLabel: String? {
        guard let season, !season.isEmpty else { return nil }
        let name = season.prefix(1).uppercased() + season.dropFirst().lowercased()
        if let year {
            return "\(name) \(year)"
        }
        return name
    }
}