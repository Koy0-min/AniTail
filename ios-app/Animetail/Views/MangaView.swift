import SwiftUI

/// Android Animetail / Tachiyomi-style Manga tab powered by on-device `.jar`
/// manga extensions (`JVMExtensionHost`) plus the saved manga library.
struct MangaView: View {
    enum TabMode: String, CaseIterable, Identifiable {
        case browse = "Sources"
        case saved = "Library"
        var id: String { rawValue }
    }

    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(MangaLibraryStore.self) private var mangaLibrary

    @State private var mode: TabMode = .browse
    @State private var showExtensionsSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $mode) {
                    ForEach(TabMode.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                if mode == .browse {
                    sourcesBody
                } else {
                    savedBody
                }
            }
            .navigationTitle("Manga")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showExtensionsSheet = true
                    } label: {
                        Image(systemName: "puzzlepiece.extension")
                    }
                }
            }
            .sheet(isPresented: $showExtensionsSheet) {
                NavigationStack {
                    ExtensionsView()
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { showExtensionsSheet = false }
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private var sourcesBody: some View {
        if jvmHost.allMangaSources.isEmpty {
            ContentUnavailableView {
                Label("No manga extensions installed", systemImage: "book.closed")
            } description: {
                Text("Add a Tachiyomi/Mihon index.min.json repo in Extensions to install on-device .jar manga sources.")
            } actions: {
                Button("Open Extensions") {
                    showExtensionsSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            List {
                Section("Installed Manga Sources (\(jvmHost.allMangaSources.count))") {
                    ForEach(jvmHost.allMangaSources) { source in
                        NavigationLink {
                            JVMExtensionBrowseView(source: source)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "book.closed.fill")
                                    .font(.title3)
                                    .foregroundStyle(Theme.brand)
                                    .frame(width: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.name)
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(source.lang.uppercased()) · On-Device JAR")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var savedBody: some View {
        if mangaLibrary.entries.isEmpty {
            ContentUnavailableView {
                Label("No saved manga", systemImage: "books.vertical")
            } description: {
                Text("Manga you read from your installed extensions appear here with your read progress.")
            }
        } else {
            List {
                ForEach(mangaLibrary.entries) { entry in
                    if let source = jvmHost.allMangaSources.first(where: { $0.id == entry.moduleId }) {
                        NavigationLink {
                            JVMMangaDetailView(
                                source: source,
                                manga: JVMMediaItem(
                                    url: entry.href,
                                    title: entry.title,
                                    thumbnailUrl: entry.coverImageURL?.absoluteString,
                                    author: nil,
                                    description: nil,
                                    genre: nil
                                )
                            )
                        } label: {
                            savedRow(entry)
                        }
                    } else {
                        savedRow(entry)
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        mangaLibrary.remove(mangaLibrary.entries[idx].id)
                    }
                }
            }
        }
    }

    private func savedRow(_ entry: SavedManga) -> some View {
        HStack(spacing: 12) {
            HeaderAsyncImage(url: entry.coverImageURL, headers: [:], contentMode: .fill)
                .frame(width: 48, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(entry.sourceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let last = entry.lastReadChapterNumber {
                    let label = last.rounded() == last ? "\(Int(last))" : String(format: "%.1f", last)
                    Text("Last read: Ch. \(label) · \(entry.readChapterHrefs.count) read")
                        .font(.caption2)
                        .foregroundStyle(Theme.brand)
                }
            }
        }
    }
}

#Preview {
    MangaView()
        .environment(JVMExtensionHost())
        .environment(MangaLibraryStore())
}
