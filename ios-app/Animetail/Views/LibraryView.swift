import SwiftUI

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @State private var filter: WatchStatus?

    private var filteredEntries: [LibraryEntry] {
        guard let filter else { return library.entries }
        return library.entries.filter { $0.status == filter }
    }

    var body: some View {
        NavigationStack {
            Group {
                if library.entries.isEmpty {
                    emptyState
                } else {
                    List(filteredEntries) { entry in
                        NavigationLink(value: entry.summaryAnime()) {
                            row(for: entry)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                library.remove(entry.animeId)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Library")
            .toolbar { filterMenu }
            .navigationDestination(for: Anime.self) { AnimeDetailView(anime: $0) }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Your library is empty", systemImage: "books.vertical")
        } description: {
            Text("Add anime from Home or Search to track them here.")
        }
    }

    private var filterMenu: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Menu {
                Picker("Status", selection: $filter) {
                    Text("All").tag(WatchStatus?.none)
                    ForEach(WatchStatus.allCases) { status in
                        Text(status.label).tag(WatchStatus?.some(status))
                    }
                }
            } label: {
                Label(filter?.label ?? "All", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
    }

    private func row(for entry: LibraryEntry) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: entry.coverImageURL) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                Rectangle().fill(.quaternary)
            }
            .frame(width: 44, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Text(entry.progressText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Label(entry.status.label, systemImage: entry.status.systemImage)
                    .font(.caption2)
                    .foregroundStyle(Theme.brand)
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    LibraryView()
        .environment(LibraryStore(fileName: "preview-library.json"))
}