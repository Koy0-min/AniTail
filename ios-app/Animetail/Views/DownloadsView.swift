import SwiftUI

/// Persistent download queue and offline episode library (Aidoku-inspired).
struct DownloadsView: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(ExtensionStore.self) private var extensions

    @State private var offlinePlayback: PlaybackSession?

    private var activeItems: [DownloadItem] {
        downloads.items.filter { $0.state == .downloading || $0.state == .queued }
    }

    private var failedItems: [DownloadItem] {
        downloads.items.filter { $0.state == .failed }
    }

    private var completedItems: [DownloadItem] {
        downloads.items.filter { $0.state == .completed }
    }

    var body: some View {
        NavigationStack {
            Group {
                if downloads.items.isEmpty {
                    ContentUnavailableView {
                        Label("No downloads yet", systemImage: "arrow.down.circle")
                    } description: {
                        Text(
                            "Long-press any episode on an anime's detail page (with an active JS extension) "
                                + "to download it for offline playback."
                        )
                    }
                } else {
                    List {
                        if !activeItems.isEmpty {
                            Section("In Progress") {
                                ForEach(activeItems) { item in
                                    downloadRow(item)
                                }
                            }
                        }

                        if !failedItems.isEmpty {
                            Section("Failed") {
                                ForEach(failedItems) { item in
                                    downloadRow(item)
                                }
                            }
                        }

                        if !completedItems.isEmpty {
                            Section("Downloaded (\(completedItems.count))") {
                                ForEach(completedItems) { item in
                                    downloadRow(item)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Downloads")
            .toolbar {
                if !completedItems.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear Done", role: .destructive) {
                            downloads.clearCompleted()
                        }
                    }
                }
            }
            .fullScreenCover(item: $offlinePlayback) { session in
                VideoPlayerView(session: session)
            }
        }
    }

    private func downloadRow(_ item: DownloadItem) -> some View {
        Button {
            handleTap(item)
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: item.coverImageURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(.quaternary)
                }
                .frame(width: 44, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.animeTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text("Episode \(item.episodeDisplayNumber)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if item.state == .downloading {
                        ProgressView(value: item.progress)
                            .tint(Theme.brand)
                    }

                    Text(item.subtitleText)
                        .font(.caption2)
                        .foregroundStyle(item.state == .failed ? .orange : .secondary)
                        .lineLimit(2)
                }

                Spacer()

                statusIcon(for: item)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                downloads.remove(item.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func statusIcon(for item: DownloadItem) -> some View {
        switch item.state {
        case .queued, .downloading:
            ProgressView()
        case .completed:
            Image(systemName: "play.circle.fill")
                .font(.title3)
                .foregroundStyle(Theme.brand)
        case .failed:
            Image(systemName: "arrow.clockwise.circle")
                .font(.title3)
                .foregroundStyle(.orange)
        }
    }

    private func handleTap(_ item: DownloadItem) {
        switch item.state {
        case .failed:
            downloads.retry(item.id)
        case .completed:
            guard let localURL = downloads.localURL(for: item) else { return }
            let anime = Anime(
                id: item.animeId,
                title: item.animeTitle,
                coverImageURL: item.coverImageURL
            )
            let episode = ExtensionEpisode(number: item.episodeNumber, href: item.episodeHref)
            let localSource = StreamSource(url: localURL, headers: [:], quality: "Offline")
            let fallbackModule = extensions.activeModule ?? ExtensionModule(
                manifestURL: "offline",
                sourceName: "Offline",
                scriptUrl: "",
                asyncJS: false,
                softsub: false,
                scriptSource: "",
                installedAt: Date()
            )
            offlinePlayback = PlaybackSession(
                anime: anime,
                episode: episode,
                allEpisodes: [episode],
                sources: [localSource],
                module: fallbackModule
            )
        case .queued, .downloading:
            break
        }
    }
}

#Preview {
    DownloadsView()
        .environment(DownloadManager())
        .environment(ExtensionStore())
}
