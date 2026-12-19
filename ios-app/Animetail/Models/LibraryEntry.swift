import Foundation

enum WatchStatus: String, Codable, CaseIterable, Identifiable {
    case planning
    case watching
    case completed
    case paused
    case dropped

    var id: String { rawValue }

    var label: String {
        switch self {
        case .planning: return "Planning"
        case .watching: return "Watching"
        case .completed: return "Completed"
        case .paused: return "Paused"
        case .dropped: return "Dropped"
        }
    }

    var systemImage: String {
        switch self {
        case .planning: return "clock"
        case .watching: return "play.circle"
        case .completed: return "checkmark.circle"
        case .paused: return "pause.circle"
        case .dropped: return "xmark.circle"
        }
    }
}

/// A show the user has saved to their library.
///
/// Title/cover are snapshotted at add-time so the library renders offline;
/// the detail screen re-fetches fresh data from the catalog by id.
struct LibraryEntry: Codable, Identifiable {
    let animeId: Int
    var title: String
    var coverImageURL: URL?
    var totalEpisodes: Int?
    var addedAt: Date
    var status: WatchStatus
    var episodesWatched: Int
    /// Whether the entry has been pushed to the user's AniList list.
    /// `nil` = never synced (entries saved before the tracking feature).
    var anilistTracked: Bool?

    var id: Int { animeId }

    var isTrackedOnAniList: Bool { anilistTracked == true }

    var progressText: String {
        if let totalEpisodes, totalEpisodes > 0 {
            return "\(episodesWatched)/\(totalEpisodes) episodes"
        }
        return "\(episodesWatched) episode\(episodesWatched == 1 ? "" : "s") watched"
    }
}

extension LibraryEntry {
    /// A catalog-shaped stand-in so library rows can render through
    /// `AnimeCard` and navigate via `Anime` values (e.g. Continue Watching).
    func summaryAnime() -> Anime {
        Anime(
            id: animeId,
            title: title,
            coverImageURL: coverImageURL,
            episodes: totalEpisodes
        )
    }
}