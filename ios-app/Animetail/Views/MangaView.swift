import SwiftUI

/// Browse and search manga directly through installed JS extensions, or open
/// saved manga from the local manga library.
struct MangaView: View {
    enum TabMode: String, CaseIterable, Identifiable {
        case browse = "Browse"
        case saved = "Saved"
        var id: String { rawValue }
    }

    @Environment(ExtensionStore.self) private var extensions
    @Environment(MangaLibraryStore.self) private var mangaLibrary

    @State private var mode: TabMode = .browse
    @State private var selectedModuleId: String?
    @State private var searchText = ""
    @State private var results: [ExtensionSearchResult] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showExtensionsSheet = false

    private var selectedModule: ExtensionModule? {
        if let selectedModuleId,
           let match = extensions.modules.first(where: { $0.id == selectedModuleId }) {
            return match
        }
        return extensions.modules.first(where: {
            ($0.type?.lowercased().contains("manga") == true)
                || ($0.streamType?.lowercased().contains("manga") == true)
        }) ?? extensions.activeModule
    }

    private let columns = [GridItem(.adaptive(minimum: 112), spacing: 12)]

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
                    browseBody
                } else {
                    savedBody
                }
            }
            .navigationTitle("Manga")
            .searchable(
                text: $searchText,
                prompt: selectedModule.map { "Search \($0.sourceName)…" } ?? "Search manga…"
            )
            .onSubmit(of: .search) {
                Task { await runSearch() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    sourceMenu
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
            .task(id: selectedModule?.id) {
                if mode == .browse {
                    await loadBrowse()
                }
            }
            .onChange(of: searchText) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && mode == .browse {
                    Task { await loadBrowse() }
                }
            }
        }
    }

    // MARK: - Source Picker

    @ViewBuilder
    private var sourceMenu: some View {
        Menu {
            if !extensions.modules.isEmpty {
                Section("Installed Extensions") {
                    ForEach(extensions.modules) { module in
                        Button {
                            selectedModuleId = module.id
                        } label: {
                            HStack {
                                Text(module.sourceName)
                                if selectedModule?.id == module.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
            Button {
                showExtensionsSheet = true
            } label: {
                Label("Manage Extensions…", systemImage: "puzzlepiece.extension")
            }
        } label: {
            Label(selectedModule?.sourceName ?? "Sources", systemImage: "puzzlepiece.extension")
        }
    }

    // MARK: - Browse via Extension

    @ViewBuilder
    private var browseBody: some View {
        if let module = selectedModule {
            if isLoading && results.isEmpty {
                ProgressView("Loading from \(module.sourceName)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, results.isEmpty {
                ContentUnavailableView {
                    Label("Could not load manga", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Retry") {
                        Task { await searchText.isEmpty ? loadBrowse() : runSearch() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if results.isEmpty {
                ContentUnavailableView {
                    Label("No manga found", systemImage: "book.closed")
                } description: {
                    Text("Use the search bar above to search \(module.sourceName).")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(results) { item in
                            NavigationLink {
                                MangaDetailView(manga: item, module: module)
                            } label: {
                                mangaCard(
                                    title: item.title,
                                    imageURL: item.imageURL,
                                    headers: module.baseUrl.map { ["Referer": $0] } ?? [:]
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
                .refreshable {
                    if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        await loadBrowse()
                    } else {
                        await runSearch()
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("No extensions installed", systemImage: "puzzlepiece.extension")
            } description: {
                Text("Install a manga JS extension to browse and read manga directly in Animetail.")
            } actions: {
                Button("Add Extension") {
                    showExtensionsSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Saved Manga Library

    @ViewBuilder
    private var savedBody: some View {
        if mangaLibrary.entries.isEmpty {
            ContentUnavailableView {
                Label("No saved manga", systemImage: "books.vertical")
            } description: {
                Text("Browse an extension and save manga to track your read chapters here.")
            }
        } else {
            List {
                ForEach(mangaLibrary.entries) { entry in
                    if let module = extensions.modules.first(where: { $0.id == entry.moduleId }) {
                        NavigationLink {
                            MangaDetailView(
                                manga: ExtensionSearchResult(
                                    title: entry.title,
                                    image: entry.coverImageURL?.absoluteString,
                                    href: entry.href
                                ),
                                module: module
                            )
                        } label: {
                            savedRow(entry, headers: module.baseUrl.map { ["Referer": $0] } ?? [:])
                        }
                    } else {
                        savedRow(entry, headers: [:])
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

    private func savedRow(_ entry: SavedManga, headers: [String: String]) -> some View {
        HStack(spacing: 12) {
            HeaderAsyncImage(url: entry.coverImageURL, headers: headers, contentMode: .fill)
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

    private func mangaCard(title: String, imageURL: URL?, headers: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HeaderAsyncImage(url: imageURL, headers: headers, contentMode: .fill)
                .frame(height: 165)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.quaternary)
                )

            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(2)
                .foregroundStyle(.primary)
        }
    }

    // MARK: - Loading

    private func loadBrowse() async {
        guard let module = selectedModule else {
            results = []
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            results = try await extensions.browse(using: module)
        } catch {
            errorMessage = error.localizedDescription
            results = []
        }
    }

    private func runSearch() async {
        guard let module = selectedModule else { return }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            await loadBrowse()
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            results = try await extensions.search(keyword: query, using: module)
        } catch {
            errorMessage = error.localizedDescription
            results = []
        }
    }
}

#Preview {
    MangaView()
        .environment(ExtensionStore())
        .environment(MangaLibraryStore())
}
