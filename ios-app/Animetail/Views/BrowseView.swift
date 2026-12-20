import SwiftUI

/// Aniyomi / Animetail-style Browse tab:
/// - **Anime**: Installed on-device Aniyomi `.jar` anime sources + global AniList catalog search
/// - **Manga**: Installed on-device Tachiyomi `.jar` manga sources
/// - **Extensions**: Manage installed on-device `.jar` extensions & add `index.min.json` repos
struct BrowseView: View {
    enum BrowseSegment: String, CaseIterable, Identifiable {
        case anime = "Anime"
        case manga = "Manga"
        case extensions = "Extensions"
        var id: String { rawValue }
    }

    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(RepoStore.self) private var repoStore

    @State private var segment: BrowseSegment = .anime
    @State private var query = ""
    @State private var aniListResults: [Anime] = []
    @State private var isSearchingAniList = false
    @State private var searchError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Browse", selection: $segment) {
                    ForEach(BrowseSegment.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                switch segment {
                case .anime:
                    animeBrowseList
                case .manga:
                    mangaBrowseList
                case .extensions:
                    ExtensionsView(embeddedInBrowse: true)
                }
            }
            .navigationTitle("Browse")
            .navigationDestination(for: Anime.self) { AnimeDetailView(anime: $0) }
            .task {
                if jvmHost.isRuntimeAvailable,
                   !jvmHost.isStarted,
                   jvmHost.installedExtensions.contains(where: { $0.sources.isEmpty }) {
                    try? await jvmHost.ensureStarted()
                }
            }
        }
    }

    // MARK: - Anime Sources + AniList Global Search

    private var animeBrowseList: some View {
        List {
            Section("Global Anime Search (AniList)") {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search any anime title…", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { Task { await searchAniList() } }

                    if !query.isEmpty {
                        Button {
                            query = ""
                            aniListResults = []
                            searchError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if isSearchingAniList {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Searching AniList…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let searchError {
                    Text(searchError)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if !aniListResults.isEmpty {
                    ForEach(aniListResults.prefix(12)) { anime in
                        NavigationLink(value: anime) {
                            HStack(spacing: 10) {
                                AsyncImage(url: anime.coverImageURL) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Rectangle().fill(.quaternary)
                                }
                                .frame(width: 40, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 6))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(anime.title)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(2)
                                    if let eps = anime.episodes {
                                        Text("\(eps) episodes")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Section {
                if jvmHost.allAnimeSources.isEmpty {
                    ContentUnavailableView {
                        Label("No anime extensions installed", systemImage: "play.tv")
                    } description: {
                        Text("Switch to the Extensions tab to add an Aniyomi index.min.json repo and install anime sources on-device.")
                    } actions: {
                        Button("Open Extensions") { segment = .extensions }
                            .buttonStyle(.borderedProminent)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(jvmHost.allAnimeSources) { source in
                        NavigationLink {
                            JVMExtensionBrowseView(source: source)
                        } label: {
                            sourceRow(source, icon: "play.tv.fill")
                        }
                    }
                }
            } header: {
                Text("Anime Sources (\(jvmHost.allAnimeSources.count))")
            }
        }
    }

    // MARK: - Manga Sources

    private var mangaBrowseList: some View {
        List {
            Section {
                if jvmHost.allMangaSources.isEmpty {
                    ContentUnavailableView {
                        Label("No manga extensions installed", systemImage: "book.closed")
                    } description: {
                        Text("Switch to the Extensions tab to add a Tachiyomi/Mihon index.min.json repo and install manga sources on-device.")
                    } actions: {
                        Button("Open Extensions") { segment = .extensions }
                            .buttonStyle(.borderedProminent)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(jvmHost.allMangaSources) { source in
                        NavigationLink {
                            JVMExtensionBrowseView(source: source)
                        } label: {
                            sourceRow(source, icon: "book.closed.fill")
                        }
                    }
                }
            } header: {
                Text("Manga Sources (\(jvmHost.allMangaSources.count))")
            }
        }
    }

    private func sourceRow(_ source: JVMSourceDescriptor, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(Theme.brand)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name)
                    .font(.subheadline.weight(.medium))
                Text("\(source.lang.uppercased()) · On-Device JAR")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func searchAniList() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        isSearchingAniList = true
        searchError = nil
        defer { isSearchingAniList = false }
        do {
            aniListResults = try await AniListClient.shared.search(trimmed, filters: SearchFilters())
        } catch {
            searchError = error.localizedDescription
        }
    }
}

#Preview {
    BrowseView()
        .environment(JVMExtensionHost())
        .environment(RepoStore())
}
