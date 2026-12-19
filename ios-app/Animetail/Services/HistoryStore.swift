import Foundation
import Observation

struct WatchHistoryItem: Codable, Identifiable, Hashable {
    var id: String { "\(animeId)-\(episodeHref)" }

    let animeId: Int
    var animeTitle: String
    var coverImageURL: URL?
    var episodeNumber: Double
    var episodeDisplayNumber: String
    var episodeHref: String
    var positionSeconds: Double
    var durationSeconds: Double
    var watchedAt: Date

    var progressRatio: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }

    var formattedPosition: String {
        Self.formatTime(positionSeconds)
    }

    var formattedDuration: String {
        Self.formatTime(durationSeconds)
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

/// Persistent watch history and per-episode resume positions (Aidoku-style).
@Observable
final class HistoryStore {
    private(set) var items: [WatchHistoryItem] = []

    private let fileURL: URL
    private let maxItems = 250

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(fileName: String = "history.json") {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Animetail", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(fileName)
        load()
    }

    func savedPosition(animeId: Int, episodeHref: String) -> Double? {
        guard let entry = items.first(where: { $0.animeId == animeId && $0.episodeHref == episodeHref }),
              entry.positionSeconds >= 5,
              entry.progressRatio < 0.95
        else { return nil }
        return entry.positionSeconds
    }

    func record(
        anime: Anime,
        episode: ExtensionEpisode,
        positionSeconds: Double,
        durationSeconds: Double
    ) {
        // Android "Incognito mode": pauses history.
        if UserDefaults.standard.bool(forKey: MoreKeys.incognito) { return }
        let entry = WatchHistoryItem(
            animeId: anime.id,
            animeTitle: anime.title,
            coverImageURL: anime.coverImageURL,
            episodeNumber: episode.number,
            episodeDisplayNumber: episode.displayNumber,
            episodeHref: episode.href,
            positionSeconds: max(0, positionSeconds),
            durationSeconds: max(0, durationSeconds),
            watchedAt: Date()
        )

        items.removeAll { $0.id == entry.id }
        items.insert(entry, at: 0)
        if items.count > maxItems {
            items = Array(items.prefix(maxItems))
        }
        save()
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        items = []
        save()
    }

    func replaceAll(with imported: [WatchHistoryItem]) {
        items = imported.sorted { $0.watchedAt > $1.watchedAt }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode([WatchHistoryItem].self, from: data)
        else { return }
        items = decoded
    }

    private func save() {
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
