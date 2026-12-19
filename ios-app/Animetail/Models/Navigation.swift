import Foundation

/// Mirrors Android `TopLevelRoute` (eu.kanade.tachiyomi.ui.home.HomeScreen).
enum TopLevelTab: String, CaseIterable, Identifiable, Hashable {
    case animeLibrary, mangaLibrary, updates, history, browse, more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .animeLibrary: return "Anime"
        case .mangaLibrary: return "Manga"
        case .updates: return "Updates"
        case .history: return "History"
        case .browse: return "Browse"
        case .more: return "More"
        }
    }

    var systemImage: String {
        switch self {
        case .animeLibrary: return "play.rectangle.on.rectangle.fill"
        case .mangaLibrary: return "books.vertical.fill"
        case .updates: return "bell.badge.fill"
        case .history: return "clock.arrow.circlepath"
        case .browse: return "safari.fill"
        case .more: return "ellipsis"
        }
    }
}

/// Mirrors Android `NavStyle`: one top-level tab is moved into the More screen.
/// Android default is `MOVE_HISTORY_TO_MORE`.
enum NavStyle: String, CaseIterable, Identifiable {
    case moveMangaToMore, moveUpdatesToMore, moveHistoryToMore, moveBrowseToMore

    var id: String { rawValue }

    var moreTab: TopLevelTab {
        switch self {
        case .moveMangaToMore: return .mangaLibrary
        case .moveUpdatesToMore: return .updates
        case .moveHistoryToMore: return .history
        case .moveBrowseToMore: return .browse
        }
    }

    var label: String {
        switch self {
        case .moveMangaToMore: return "Move Manga to More"
        case .moveUpdatesToMore: return "Move Updates to More"
        case .moveHistoryToMore: return "Move History to More"
        case .moveBrowseToMore: return "Move Browse to More"
        }
    }

    var tabs: [TopLevelTab] {
        [.animeLibrary, .mangaLibrary, .updates, .history, .browse, .more]
            .filter { $0 != moreTab }
    }
}

/// Shared `@AppStorage` keys for the More-screen toggles.
enum MoreKeys {
    static let navStyle = "navStyle"
    static let downloadedOnly = "downloadedOnly"
    static let incognito = "incognitoMode"
}
