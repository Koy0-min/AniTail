import SwiftUI

/// Saved Anime Library tab (Aniyomi / Animetail-style).
struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @State private var filter: WatchStatus?
    @State private var searchText = ""
    @AppStorage("animeLibraryGridMode") private var useGrid = true

    private var filteredEntries: [LibraryEntry] {
        library.entries.filter { entry in
            if let filter, entry.status != filter { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty && !entry.title.localizedCaseInsensitiveContains(q) {
                return false
            }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !library.entries.isEmpty {
                    statusChipBar
                }

                Group {
                    if library.entries.isEmpty {
                        emptyState
                    } else if filteredEntries.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    } else if useGrid {
                        gridContent
                    } else {
                        listContent
                    }
                }
            }
            .navigationTitle("Anime")
            .searchable(text: $searchText, prompt: "Search saved anime…")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { useGrid.toggle() }
                    } label: {
                        Image(systemName: useGrid ? "list.bullet" : "square.grid.2x2")
                    }
                    .accessibilityLabel(useGrid ? "Switch to list view" : "Switch to grid view")
                }
            }
            .navigationDestination(for: Anime.self) { AnimeDetailView(anime: $0) }
        }
    }

    private var statusChipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                statusChip(label: "All (\(library.entries.count))", status: nil)
                ForEach(WatchStatus.allCases) { status in
                    let count = library.entries.filter { $0.status == status }.count
                    if count > 0 || filter == status {
                        statusChip(label: "\(status.label) (\(count))", status: status)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    private func statusChip(label: String, status: WatchStatus?) -> some View {
        let selected = filter == status
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) { filter = status }
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? Theme.brand : Color(.secondarySystemBackground), in: Capsule())
                .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var gridContent: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 112), spacing: 12)],
                spacing: 14
            ) {
                ForEach(filteredEntries) { entry in
                    NavigationLink(value: entry.summaryAnime()) {
                        VStack(alignment: .leading, spacing: 5) {
                            ZStack(alignment: .topLeading) {
                                AsyncImage(url: entry.coverImageURL) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Rectangle().fill(.quaternary)
                                }
                                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                Text(entry.progressText)
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.72), in: Capsule())
                                    .padding(6)
                            }

                            Text(entry.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            library.remove(entry.animeId)
                        } label: {
                            Label("Remove from Library", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 16)
        }
    }

    private var listContent: some View {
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

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No saved anime", systemImage: "play.tv")
        } description: {
            Text("Open the Browse tab to search anime or browse your installed Aniyomi extensions and save shows here.")
        }
    }

    private func row(for entry: LibraryEntry) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: entry.coverImageURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.quaternary)
            }
            .frame(width: 46, height: 68)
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
