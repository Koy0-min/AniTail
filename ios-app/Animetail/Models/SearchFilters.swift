import Foundation

/// A picker row: raw AniList enum value + human-readable label.
struct FilterOption: Identifiable, Hashable {
    let value: String
    let label: String
    var id: String { value }
}

/// Search refinements offered on the Search tab, mapped to AniList's
/// `media()` filter arguments (`genre_in`, `format_in`, `status`, `sort`).
struct SearchFilters: Equatable {
    /// AniList genre names, e.g. "Action". Empty = any.
    var genres: [String] = []
    /// Raw `MediaFormat` value, e.g. "TV". Nil = any.
    var format: String?
    /// Raw `MediaStatus` value, e.g. "RELEASING". Nil = any.
    var status: String?
    /// Raw `MediaSort` value. Nil = AniList's default relevance order.
    var sort: String?

    // MARK: - Option lists

    static let genreOptions: [String] = [
        "Action", "Adventure", "Comedy", "Drama", "Fantasy", "Horror",
        "Mecha", "Music", "Mystery", "Psychological", "Romance",
        "Sci-Fi", "Slice of Life", "Sports", "Supernatural", "Thriller",
    ]

    static let formatOptions: [FilterOption] = [
        FilterOption(value: "TV", label: "TV"),
        FilterOption(value: "TV_SHORT", label: "TV Short"),
        FilterOption(value: "MOVIE", label: "Movie"),
        FilterOption(value: "SPECIAL", label: "Special"),
        FilterOption(value: "OVA", label: "OVA"),
        FilterOption(value: "ONA", label: "ONA"),
    ]

    static let statusOptions: [FilterOption] = [
        FilterOption(value: "RELEASING", label: "Airing"),
        FilterOption(value: "FINISHED", label: "Finished"),
        FilterOption(value: "NOT_YET_RELEASED", label: "Upcoming"),
        FilterOption(value: "CANCELLED", label: "Cancelled"),
        FilterOption(value: "HIATUS", label: "Hiatus"),
    ]

    static let sortOptions: [FilterOption] = [
        FilterOption(value: "SCORE", label: "Relevance"),
        FilterOption(value: "TRENDING_DESC", label: "Trending"),
        FilterOption(value: "POPULARITY_DESC", label: "Popularity"),
        FilterOption(value: "START_DATE_DESC", label: "Newest"),
        FilterOption(value: "SCORE_DESC", label: "Highest scored"),
    ]

    /// Number of non-default refinements, used for the toolbar badge.
    var activeCount: Int {
        (genres.isEmpty ? 0 : 1)
            + (format == nil ? 0 : 1)
            + (status == nil ? 0 : 1)
            + (sort == nil ? 0 : 1)
    }
}