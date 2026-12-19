import SwiftUI

/// Chronological watch history with saved playback progress bars (Aidoku-style).
struct HistoryView: View {
    @Environment(HistoryStore.self) private var history
    @State private var showClearConfirm = false

    var body: some View {
        Group {
            if history.items.isEmpty {
                ContentUnavailableView {
                    Label("No watch history", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Episodes you watch in the player appear here with your resume position.")
                }
            } else {
                List {
                    ForEach(history.items) { item in
                        NavigationLink {
                            AnimeDetailView(
                                anime: Anime(
                                    id: item.animeId,
                                    title: item.animeTitle,
                                    coverImageURL: item.coverImageURL
                                )
                            )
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
                                        .lineLimit(1)

                                    HStack(spacing: 6) {
                                        Text("Ep \(item.episodeDisplayNumber)")
                                        if item.durationSeconds > 0 {
                                            Text("· \(item.formattedPosition) / \(item.formattedDuration)")
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                    if item.durationSeconds > 0 {
                                        ProgressView(value: item.progressRatio)
                                            .tint(Theme.brand)
                                    }

                                    Text(item.watchedAt, style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            history.remove(history.items[index].id)
                        }
                    }
                }
            }
        }
        .navigationTitle("Watch History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !history.items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            }
        }
        .confirmationDialog(
            "Clear all watch history?",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                history.clearAll()
            }
        }
    }
}

#Preview {
    NavigationStack {
        HistoryView()
            .environment(HistoryStore())
            .environment(LibraryStore())
            .environment(TrackingStore())
            .environment(JVMExtensionHost())
    }
}
