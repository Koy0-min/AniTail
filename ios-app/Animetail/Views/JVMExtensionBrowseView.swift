import SwiftUI

/// Browse Popular, Latest, or Search results from an on-device `.jar` extension
/// (either Tachiyomi manga or Aniyomi anime) running inside the embedded JVM.
struct JVMExtensionBrowseView: View {
    let source: JVMSourceDescriptor

    @Environment(JVMExtensionHost.self) private var jvmHost
    @State private var items: [JVMMediaItem] = []
    private struct WebViewTarget: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var mode: BrowseMode = .popular
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var webViewTarget: WebViewTarget?

    enum BrowseMode: String, CaseIterable, Identifiable {
        case popular = "Popular"
        case latest = "Latest"
        var id: String { rawValue }
    }

    private let columns = [GridItem(.adaptive(minimum: 112), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            if source.supportsLatest {
                Picker("Mode", selection: $mode) {
                    ForEach(BrowseMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .onChange(of: mode) { _, _ in
                    Task { await loadBrowse() }
                }
            }

            Group {
                if isLoading && items.isEmpty {
                    ProgressView("Loading \(source.name)…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, items.isEmpty {
                    ContentUnavailableView {
                        Label("Extension Error", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Retry") { Task { await loadBrowse() } }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(items) { item in
                                NavigationLink {
                                    if source.kind == .manga {
                                        JVMMangaDetailView(source: source, manga: item)
                                    } else {
                                        JVMAnimeDetailView(source: source, anime: item)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HeaderAsyncImage(
                                            url: item.thumbnailUrl.flatMap { URL(string: $0) },
                                            headers: [:],
                                            contentMode: .fill
                                        )
                                        .frame(height: 165)
                                        .frame(maxWidth: .infinity)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))

                                        Text(item.title)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(2)
                                            .foregroundStyle(.primary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                }
            }
        }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await openSourceWebView() }
                } label: {
                    Label("Open in WebView", systemImage: "globe")
                }
            }
        }
        .sheet(item: $webViewTarget) { target in
            CloudflareWebViewSheet(
                url: target.url,
                userAgent: CloudflareSolver.currentUserAgent,
                isAutomaticChallenge: false,
                title: source.name
            ) { ok, _, cookies in
                guard ok else { return }
                Task {
                    await jvmHost.syncCookies(url: target.url, cookies: cookies)
                    await loadBrowse()
                }
            }
        }
        .searchable(text: $searchText, prompt: "Search \(source.name)…")
        .onSubmit(of: .search) { Task { await runSearch() } }
        .task(id: source.id) { await loadBrowse() }
    }

    private func openSourceWebView() async {
        let rawURL = source.baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved: String?
        if let rawURL, !rawURL.isEmpty {
            resolved = rawURL
        } else {
            resolved = await jvmHost.getSourceBaseUrl(sourceId: source.id)
        }
        if let resolved, let url = URL(string: resolved) {
            webViewTarget = WebViewTarget(url: url)
        }
    }

    private func loadBrowse() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            switch (source.kind, mode) {
            case (.manga, .popular):
                items = try await jvmHost.getPopularManga(sourceId: source.id)
            case (.manga, .latest):
                items = try await jvmHost.getLatestManga(sourceId: source.id)
            case (.anime, .popular):
                items = try await jvmHost.getPopularAnime(sourceId: source.id)
            case (.anime, .latest):
                items = try await jvmHost.getLatestAnime(sourceId: source.id)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runSearch() async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            await loadBrowse()
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            if source.kind == .manga {
                items = try await jvmHost.getSearchManga(sourceId: source.id, query: q)
            } else {
                items = try await jvmHost.getSearchAnime(sourceId: source.id, query: q)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - On-Device Manga Detail -> MangaReaderView

struct JVMMangaDetailView: View {
    let source: JVMSourceDescriptor
    let manga: JVMMediaItem

    @Environment(JVMExtensionHost.self) private var jvmHost
    @State private var chapters: [JVMChapterItem] = []
    @State private var isLoading = false
    @State private var resolvingId: String?
    @State private var readerSession: MangaReaderSession?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    HeaderAsyncImage(
                        url: manga.thumbnailUrl.flatMap { URL(string: $0) },
                        headers: [:],
                        contentMode: .fill
                    )
                    .frame(width: 84, height: 124)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(manga.title)
                            .font(.headline)
                        Label("\(source.name) · On-Device JAR", systemImage: "cpu")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Chapters (\(chapters.count))") {
                if isLoading {
                    ProgressView("Loading chapters…")
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.orange)
                } else {
                    ForEach(chapters) { ch in
                        Button {
                            openChapter(ch)
                        } label: {
                            HStack {
                                Text(ch.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if resolvingId == ch.id {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(resolvingId != nil)
                    }
                }
            }
        }
        .navigationTitle(manga.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: manga.id) { await loadChapters() }
        .fullScreenCover(item: $readerSession) { session in
            MangaReaderView(initialSession: session)
        }
    }

    private func loadChapters() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            chapters = try await jvmHost.getChapterList(sourceId: source.id, manga: manga)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openChapter(_ ch: JVMChapterItem) {
        resolvingId = ch.id
        Task {
            defer { resolvingId = nil }
            do {
                let pages = try await jvmHost.getPageList(sourceId: source.id, chapter: ch)
                let mappedChapter = MangaChapter(
                    number: ch.chapterNumber >= 0 ? ch.chapterNumber : 0,
                    href: ch.url,
                    title: ch.name
                )
                let allMapped = chapters.map {
                    MangaChapter(
                        number: $0.chapterNumber >= 0 ? $0.chapterNumber : 0,
                        href: $0.url,
                        title: $0.name
                    )
                }
                let searchResult = ExtensionSearchResult(
                    title: manga.title,
                    image: manga.thumbnailUrl,
                    href: manga.url
                )
                readerSession = MangaReaderSession(
                    manga: searchResult,
                    sourceId: source.id,
                    sourceName: source.name,
                    chapter: mappedChapter,
                    allChapters: allMapped,
                    pages: pages
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - On-Device Anime Detail -> VideoPlayerView (with custom headers & subtitles)

struct JVMAnimeDetailView: View {
    let source: JVMSourceDescriptor
    let anime: JVMMediaItem

    @Environment(JVMExtensionHost.self) private var jvmHost
    @State private var episodes: [JVMEpisodeItem] = []
    @State private var isLoading = false
    @State private var resolvingId: String?
    @State private var playbackSession: PlaybackSession?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    HeaderAsyncImage(
                        url: anime.thumbnailUrl.flatMap { URL(string: $0) },
                        headers: [:],
                        contentMode: .fill
                    )
                    .frame(width: 84, height: 124)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(anime.title)
                            .font(.headline)
                        Label("\(source.name) · On-Device JAR", systemImage: "cpu")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Episodes (\(episodes.count))") {
                if isLoading {
                    ProgressView("Loading episodes…")
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.orange)
                } else {
                    ForEach(episodes) { ep in
                        Button {
                            playEpisode(ep)
                        } label: {
                            HStack {
                                Text(ep.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if resolvingId == ep.id {
                                    ProgressView()
                                } else {
                                    Image(systemName: "play.circle.fill")
                                        .foregroundStyle(Theme.brand)
                                }
                            }
                        }
                        .disabled(resolvingId != nil)
                    }
                }
            }
        }
        .navigationTitle(anime.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: anime.id) { await loadEpisodes() }
        .fullScreenCover(item: $playbackSession) { session in
            VideoPlayerView(session: session)
        }
    }

    private func loadEpisodes() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            episodes = try await jvmHost.getEpisodeList(sourceId: source.id, anime: anime)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func playEpisode(_ ep: JVMEpisodeItem) {
        resolvingId = ep.id
        Task {
            defer { resolvingId = nil }
            do {
                let streams = try await jvmHost.getVideoList(sourceId: source.id, episode: ep)
                guard !streams.isEmpty else {
                    errorMessage = "No playable video streams returned for \(ep.name)."
                    return
                }
                let mappedEp = ExtensionEpisode(
                    number: ep.episodeNumber >= 0 ? ep.episodeNumber : 1,
                    href: ep.url,
                    title: ep.name
                )
                let allMapped = episodes.map {
                    ExtensionEpisode(
                        number: $0.episodeNumber >= 0 ? $0.episodeNumber : 1,
                        href: $0.url,
                        title: $0.name
                    )
                }
                let animeModel = Anime(
                    id: abs(anime.url.hashValue),
                    title: anime.title,
                    romajiTitle: anime.title,
                    descriptionText: anime.description,
                    coverImageURL: anime.thumbnailUrl.flatMap { URL(string: $0) }
                )
                playbackSession = PlaybackSession(
                    anime: animeModel,
                    episode: mappedEp,
                    allEpisodes: allMapped,
                    sources: streams,
                    sourceId: source.id,
                    sourceName: source.name
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
