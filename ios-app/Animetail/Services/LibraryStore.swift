import Foundation
import Observation

/// User library: saved shows, watch status, and episode progress.
///
/// Persisted as JSON in Application Support. Small on purpose — when the
/// rewrite grows history/tracking features this can move to SwiftData or
/// GRDB without the views noticing.
@Observable
final class LibraryStore {
    private(set) var entries: [LibraryEntry] = []

    private let fileURL: URL
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(fileName: String = "library.json") {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Animetail", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(fileName)
        load()
    }

    // MARK: - Queries

    func entry(for animeId: Int) -> LibraryEntry? {
        entries.first { $0.animeId == animeId }
    }

    func isInLibrary(_ animeId: Int) -> Bool {
        entry(for: animeId) != nil
    }

    /// Entries with progress but not finished or given up on — the Home tab's
    /// "Continue Watching" row.
    var inProgress: [LibraryEntry] {
        entries
            .filter { entry in
                entry.status == .watching
                    || (entry.episodesWatched > 0
                        && entry.status != .completed
                        && entry.status != .dropped
                        && entry.status != .planning)
            }
            .sorted { $0.addedAt > $1.addedAt }
    }

    // MARK: - Mutations

    func add(_ anime: Anime, status: WatchStatus = .planning) {
        guard entry(for: anime.id) == nil else { return }
        entries.insert(
            LibraryEntry(
                animeId: anime.id,
                title: anime.title,
                coverImageURL: anime.coverImageURL,
                totalEpisodes: anime.episodes,
                addedAt: Date(),
                status: status,
                episodesWatched: 0
            ),
            at: 0
        )
        save()
    }

    func remove(_ animeId: Int) {
        entries.removeAll { $0.animeId == animeId }
        save()
    }

    func setStatus(_ animeId: Int, _ status: WatchStatus) {
        mutate(animeId) { $0.status = status }
    }

    /// Records whether a entry is on the user's AniList list (drives the
    /// detail screen's "Track on AniList" vs "Tracked" affordance).
    func setAnilistTracked(_ animeId: Int, _ tracked: Bool) {
        mutate(animeId) { $0.anilistTracked = tracked }
    }

    func setEpisodesWatched(_ animeId: Int, _ count: Int) {
        mutate(animeId) { entry in
            entry.episodesWatched = max(0, count)
            // Reaching the known total marks the show completed, like the Android app.
            if let total = entry.totalEpisodes, total > 0, entry.episodesWatched >= total {
                entry.status = .completed
            }
        }
    }

    /// Merges an entry pulled from AniList, keeping whichever episode count is ahead.
    func upsertFromAniList(
        animeId: Int,
        title: String,
        coverImageURL: URL?,
        totalEpisodes: Int?,
        status: WatchStatus,
        episodesWatched: Int
    ) {
        if let index = entries.firstIndex(where: { $0.animeId == animeId }) {
            entries[index].anilistTracked = true
            if episodesWatched > entries[index].episodesWatched {
                entries[index].episodesWatched = episodesWatched
                entries[index].status = status
            }
            if entries[index].totalEpisodes == nil {
                entries[index].totalEpisodes = totalEpisodes
            }
            if entries[index].coverImageURL == nil {
                entries[index].coverImageURL = coverImageURL
            }
        } else {
            entries.append(
                LibraryEntry(
                    animeId: animeId,
                    title: title,
                    coverImageURL: coverImageURL,
                    totalEpisodes: totalEpisodes,
                    addedAt: Date(),
                    status: status,
                    episodesWatched: episodesWatched,
                    anilistTracked: true
                )
            )
        }
        save()
    }

    /// Merges entries restored from a JSON backup without losing local progress.
    func mergeFromBackup(_ imported: [LibraryEntry]) {
        for item in imported {
            if let idx = entries.firstIndex(where: { $0.animeId == item.animeId }) {
                if item.episodesWatched > entries[idx].episodesWatched {
                    entries[idx].episodesWatched = item.episodesWatched
                    entries[idx].status = item.status
                }
            } else {
                entries.append(item)
            }
        }
        save()
    }

    private func mutate(_ animeId: Int, _ change: (inout LibraryEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.animeId == animeId }) else { return }
        change(&entries[index])
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode([LibraryEntry].self, from: data)
        else { return }
        entries = decoded
    }

    private func save() {
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}