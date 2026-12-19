import SwiftUI

/// Port of Android `StatsScreen` (overview, episodes, trackers), computed locally.
struct StatsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(HistoryStore.self) private var history
    @Environment(DownloadManager.self) private var downloads

    var body: some View {
        let entries = library.entries
        let completed = entries.filter { $0.status == .completed }.count
        let watched = entries.reduce(0) { $0 + $1.episodesWatched }
        let total = entries.reduce(0) { $0 + ($1.totalEpisodes ?? 0) }
        let downloaded = downloads.items.filter { $0.state == .completed }.count
        let tracked = entries.filter(\.isTrackedOnAniList).count

        List {
            Section("Overview") {
                StatRow(label: "In library", value: entries.count)
                StatRow(label: "Completed", value: completed)
                StatRow(label: "History entries", value: history.items.count)
            }
            Section("Episodes") {
                StatRow(label: "Total", value: total)
                StatRow(label: "Watched", value: watched)
                StatRow(label: "Downloaded", value: downloaded)
            }
            Section("Trackers") {
                StatRow(label: "Tracked entries", value: tracked)
            }
        }
        .navigationTitle("Statistics")
    }
}

private struct StatRow: View {
    let label: String
    let value: Int

    var body: some View {
        LabeledContent(label) {
            Text(value, format: .number).monospacedDigit()
        }
    }
}
