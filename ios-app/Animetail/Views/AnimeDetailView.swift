import SwiftUI

/// Detail screen for one anime.
///
/// Renders immediately from the summary passed in (so navigation feels instant),
/// refreshes with the full catalog record via `.task`, and—when a Sora-compatible
/// JS extension is active—loads episodes and plays them in `VideoPlayerView`.
struct AnimeDetailView: View {
    let anime: Anime

    @Environment(LibraryStore.self) private var library
    @Environment(TrackingStore.self) private var tracking
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(DownloadManager.self) private var downloads

    private var activeAnimeSource: JVMSourceDescriptor? {
        jvmHost.allAnimeSources.first
    }

    @State private var full: Anime?
    @State private var loadError: String?
    @State private var descriptionExpanded = false

    // Extension matching & playback state
    @State private var searchMatches: [ExtensionSearchResult] = []
    @State private var selectedMatch: ExtensionSearchResult?
    @State private var extensionEpisodes: [ExtensionEpisode] = []
    @State private var isLoadingExtension = false
    @State private var extensionError: String?
    @State private var resolvingEpisodeId: String?
    @State private var activePlayback: PlaybackSession?
    @State private var showExtensionsSheet = false
    @State private var showMatchPicker = false

    @State private var showTrackingError = false
    @State private var trackingErrorMessage = ""

    private var display: Anime { full ?? anime }

    private var entry: LibraryEntry? {
        library.entry(for: display.id)
    }

    /// Next episode to play when tapping the primary Play button.
    private var nextEpisodeToPlay: ExtensionEpisode? {
        guard !extensionEpisodes.isEmpty else { return nil }
        let watched = entry?.episodesWatched ?? 0
        if let next = extensionEpisodes.first(where: { $0.integerNumber > watched }) {
            return next
        }
        return extensionEpisodes.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header

                VStack(alignment: .leading, spacing: 16) {
                    if let loadError, full == nil {
                        Label(loadError, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    actionBar

                    if let entry {
                        progressSection(for: entry)
                    }

                    metaRow

                    if !display.genres.isEmpty {
                        genreRow
                    }

                    if let nextAiring = display.nextAiringAt {
                        nextAiringCard(nextAiring)
                    }

                    if let description = display.descriptionText, !description.isEmpty {
                        descriptionSection(description)
                    }

                    extensionEpisodesSection

                    if !display.streamingEpisodes.isEmpty {
                        episodesSection
                    }
                }
                .padding()
            }
        }
        .navigationTitle(display.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: display.id) { await loadFull() }
        .task(id: "\(display.id)-\(activeAnimeSource?.id ?? "none")") {
            await loadExtensionEpisodes()
        }
        .fullScreenCover(item: $activePlayback) { session in
            VideoPlayerView(session: session)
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
        .sheet(isPresented: $showMatchPicker) {
            matchPickerSheet
        }
        .alert("Error", isPresented: $showTrackingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(trackingErrorMessage)
        }
    }

    // MARK: - Header

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            AsyncImage(url: display.bannerImageURL ?? display.coverImageURL) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                Theme.brand.opacity(0.25)
            }
            .frame(height: 200)
            .frame(maxWidth: .infinity)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.65)],
                startPoint: .center,
                endPoint: .bottom
            )

            HStack(alignment: .bottom, spacing: 12) {
                AsyncImage(url: display.coverImageURL) { image in
                    image
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    Rectangle().fill(.quaternary)
                }
                .frame(width: 90, height: 135)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.white.opacity(0.25))
                }
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)

                VStack(alignment: .leading, spacing: 4) {
                    Text(display.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(3)
                    if let season = display.seasonLabel {
                        Text(season)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.bottom, 10)

                Spacer(minLength: 0)
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Actions

    private var actionBar: some View {
        HStack(spacing: 12) {
            Button {
                handlePlayTap()
            } label: {
                if resolvingEpisodeId != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else if let ep = nextEpisodeToPlay {
                    Label("Play Ep \(ep.displayNumber)", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                } else {
                    Label(
                        activeAnimeSource == nil ? "Add Source" : "Play",
                        systemImage: activeAnimeSource == nil ? "puzzlepiece.extension" : "play.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(resolvingEpisodeId != nil || isLoadingExtension)

            if let entry {
                Menu {
                    Picker("Status", selection: statusBinding(for: entry)) {
                        ForEach(WatchStatus.allCases) { status in
                            Text(status.label).tag(status)
                        }
                    }
                } label: {
                    Label(entry.status.label, systemImage: entry.status.systemImage)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button(role: .destructive) {
                    library.remove(entry.animeId)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            } else {
                Button {
                    library.add(display)
                } label: {
                    Label("Add to Library", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    private func handlePlayTap() {
        guard activeAnimeSource != nil else {
            showExtensionsSheet = true
            return
        }
        if let episode = nextEpisodeToPlay {
            play(episode)
        } else {
            Task { await loadExtensionEpisodes() }
        }
    }

    private func statusBinding(for entry: LibraryEntry) -> Binding<WatchStatus> {
        Binding(
            get: { library.entry(for: entry.animeId)?.status ?? entry.status },
            set: {
                library.setStatus(entry.animeId, $0)
                syncToAniList(entry.animeId)
            }
        )
    }

    private func syncToAniList(_ animeId: Int) {
        guard let entry = library.entry(for: animeId), entry.isTrackedOnAniList else { return }
        Task { await tracking.sync(entry) }
    }

    private func trackOnAniList(_ entry: LibraryEntry) {
        Task {
            do {
                try await tracking.track(entry)
                library.setAnilistTracked(entry.animeId, true)
            } catch {
                trackingErrorMessage = error.localizedDescription
                showTrackingError = true
            }
        }
    }

    // MARK: - Progress

    private func progressSection(for entry: LibraryEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Your progress")
                    .font(.subheadline.bold())
                Spacer()
                Text(entry.progressText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let total = entry.totalEpisodes, total > 0 {
                ProgressView(
                    value: Double(min(entry.episodesWatched, total)),
                    total: Double(total)
                )
            }

            Stepper(
                value: episodesBinding(for: entry),
                in: 0...(display.episodes ?? 10_000)
            ) {
                EmptyView()
            }
            .labelsHidden()

            if tracking.isSignedIn {
                Divider()
                if entry.isTrackedOnAniList {
                    Label("Tracked on AniList", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Text("Status and episode changes sync automatically.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        trackOnAniList(entry)
                    } label: {
                        Label("Track on AniList", systemImage: "checkmark.seal")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.5)))
    }

    private func episodesBinding(for entry: LibraryEntry) -> Binding<Int> {
        Binding(
            get: { library.entry(for: entry.animeId)?.episodesWatched ?? entry.episodesWatched },
            set: {
                library.setEpisodesWatched(entry.animeId, $0)
                syncToAniList(entry.animeId)
            }
        )
    }

    // MARK: - Meta

    private var metaRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let score = display.averageScore {
                    metaChip("star.fill", "\(score)%", tint: .yellow)
                }
                if let episodes = display.episodes {
                    metaChip("tv", episodes == 1 ? "1 ep" : "\(episodes) eps")
                }
                if let format = display.formatLabel {
                    metaChip("film", format)
                }
                if let status = display.statusLabel {
                    metaChip("dot.circle", status)
                }
                if let year = display.year {
                    metaChip("calendar", String(year))
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func metaChip(_ systemImage: String, _ text: String, tint: Color = .secondary) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .foregroundStyle(tint)
            .padding(.vertical, 5)
            .padding(.horizontal, 9)
            .background(Capsule().fill(.quaternary))
    }

    private var genreRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(display.genres, id: \.self) { genre in
                    Text(genre)
                        .font(.caption)
                        .padding(.vertical, 5)
                        .padding(.horizontal, 9)
                        .background(Capsule().fill(Theme.brand.opacity(0.15)))
                        .foregroundStyle(Theme.brand)
                }
            }
        }
    }

    private func nextAiringCard(_ date: Date) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar.badge.clock")
                .font(.title3)
                .foregroundStyle(Theme.brand)

            VStack(alignment: .leading, spacing: 2) {
                if let episode = display.nextAiringEpisode {
                    Text("Episode \(episode) airs")
                        .font(.subheadline.weight(.medium))
                } else {
                    Text("Next episode")
                        .font(.subheadline.weight(.medium))
                }
                Text(date, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.5)))
    }

    // MARK: - Description

    private func descriptionSection(_ description: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Description")
                .font(.title3.bold())

            Text(description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(descriptionExpanded ? nil : 5)

            Button(descriptionExpanded ? "Show less" : "Show more") {
                descriptionExpanded.toggle()
            }
            .font(.caption)
        }
    }

    // MARK: - Extension Episodes (Dartotsu / Sora bridge)

    private var extensionEpisodesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Episodes")
                    .font(.title3.bold())
                Spacer()
                if let source = activeAnimeSource {
                    if searchMatches.count > 1 {
                        Button("Change match") {
                            showMatchPicker = true
                        }
                        .font(.caption)
                    }
                    Button {
                        showExtensionsSheet = true
                    } label: {
                        Text(source.name)
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(.quaternary))
                    }
                }
            }

            if activeAnimeSource == nil {
                Button {
                    showExtensionsSheet = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "puzzlepiece.extension")
                            .foregroundStyle(Theme.brand)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Install an Aniyomi extension to watch in-app")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("Converts .apk extensions to on-device .jar plugins")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.5)))
                }
            } else if isLoadingExtension {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading episodes from \(activeAnimeSource?.name ?? "source")…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else if let extensionError {
                VStack(alignment: .leading, spacing: 8) {
                    Label(extensionError, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button("Retry") {
                        Task { await loadExtensionEpisodes() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if extensionEpisodes.isEmpty {
                Text("No episodes matched on \(activeAnimeSource?.name ?? "active source").")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                    ForEach(extensionEpisodes) { episode in
                        let isWatched = (entry?.episodesWatched ?? 0) >= episode.integerNumber && episode.integerNumber > 0
                        let isDownloaded = downloads.localURL(animeId: display.id, episodeHref: episode.href) != nil
                        Button {
                            play(episode)
                        } label: {
                            HStack(spacing: 3) {
                                if resolvingEpisodeId == episode.id {
                                    ProgressView()
                                } else {
                                    Text(episode.displayNumber)
                                        .font(.subheadline.weight(.semibold))
                                    if isDownloaded {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.caption2)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isWatched ? Theme.brand.opacity(0.22) : Color.secondary.opacity(0.15))
                            )
                            .foregroundStyle(isWatched ? Theme.brand : .primary)
                        }
                        .disabled(resolvingEpisodeId != nil)
                        .contextMenu {
                            Button {
                                play(episode)
                            } label: {
                                Label(isDownloaded ? "Play Offline" : "Play", systemImage: "play.fill")
                            }
                            if !isDownloaded {
                                Button {
                                    download(episode)
                                } label: {
                                    Label("Download Episode", systemImage: "arrow.down.circle")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var matchPickerSheet: some View {
        NavigationStack {
            List(searchMatches) { match in
                Button {
                    selectedMatch = match
                    showMatchPicker = false
                    Task { await fetchEpisodes(for: match) }
                } label: {
                    HStack(spacing: 12) {
                        AsyncImage(url: match.imageURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Rectangle().fill(.quaternary)
                        }
                        .frame(width: 44, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                        Text(match.title)
                            .font(.subheadline)
                            .foregroundStyle(.primary)

                        Spacer()

                        if selectedMatch?.id == match.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Theme.brand)
                        }
                    }
                }
            }
            .navigationTitle("Select Source Match")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showMatchPicker = false }
                }
            }
        }
    }

    // MARK: - AniList External Episodes

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Official links")
                .font(.title3.bold())

            ForEach(display.streamingEpisodes) { episode in
                episodeRow(episode)
            }
        }
    }

    @ViewBuilder
    private func episodeRow(_ episode: StreamingEpisode) -> some View {
        let row = HStack(spacing: 10) {
            AsyncImage(url: episode.thumbnailURL) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                Rectangle().fill(.quaternary)
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(episode.title)
                    .font(.subheadline)
                    .lineLimit(2)
                if let site = episode.site {
                    Text(site)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if episode.url != nil {
                Image(systemName: "arrow.up.right.square")
                    .font(.subheadline)
                    .foregroundStyle(Theme.brand)
            }
        }
        .padding(.vertical, 2)

        if let url = episode.url {
            Link(destination: url) { row }
        } else {
            row
        }
    }

    // MARK: - Loading

    private func loadFull() async {
        do {
            full = try await AniListClient.shared.detail(id: anime.id)
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadExtensionEpisodes() async {
        guard let source = activeAnimeSource else {
            searchMatches = []
            selectedMatch = nil
            extensionEpisodes = []
            extensionError = nil
            return
        }

        isLoadingExtension = true
        extensionError = nil
        defer { isLoadingExtension = false }

        do {
            let query = display.romajiTitle.isEmpty ? display.title : display.romajiTitle
            let jvmMatches = try await jvmHost.getSearchAnime(sourceId: source.id, query: query)
            let matches = jvmMatches.map {
                ExtensionSearchResult(title: $0.title, image: $0.thumbnailUrl, href: $0.url)
            }
            searchMatches = matches
            guard let best = matches.first else {
                selectedMatch = nil
                extensionEpisodes = []
                return
            }
            selectedMatch = best
            await fetchEpisodes(for: best)
        } catch {
            extensionError = error.localizedDescription
            extensionEpisodes = []
        }
    }

    private func fetchEpisodes(for match: ExtensionSearchResult) async {
        guard let source = activeAnimeSource else { return }
        isLoadingExtension = true
        extensionError = nil
        defer { isLoadingExtension = false }

        do {
            let item = JVMMediaItem(
                url: match.href,
                title: match.title,
                thumbnailUrl: match.image,
                author: nil,
                description: nil,
                genre: nil
            )
            let eps = try await jvmHost.getEpisodeList(sourceId: source.id, anime: item)
            extensionEpisodes = eps.map {
                ExtensionEpisode(number: $0.episodeNumber >= 0 ? $0.episodeNumber : 1, href: $0.url, title: $0.name)
            }
        } catch {
            extensionError = error.localizedDescription
            extensionEpisodes = []
        }
    }

    private func play(_ episode: ExtensionEpisode) {
        guard let source = activeAnimeSource else {
            showExtensionsSheet = true
            return
        }
        if let localURL = downloads.localURL(animeId: display.id, episodeHref: episode.href) {
            activePlayback = PlaybackSession(
                anime: display,
                episode: episode,
                allEpisodes: extensionEpisodes,
                sources: [StreamSource(url: localURL, headers: [:], quality: "Offline")],
                sourceId: source.id,
                sourceName: source.name
            )
            return
        }
        resolvingEpisodeId = episode.id
        Task {
            defer { resolvingEpisodeId = nil }
            do {
                let jvmEp = JVMEpisodeItem(
                    url: episode.href,
                    name: episode.title ?? "Episode \(episode.displayNumber)",
                    episodeNumber: episode.number,
                    dateUpload: 0,
                    scanlator: nil
                )
                let streams = try await jvmHost.getVideoList(sourceId: source.id, episode: jvmEp)
                activePlayback = PlaybackSession(
                    anime: display,
                    episode: episode,
                    allEpisodes: extensionEpisodes,
                    sources: streams,
                    sourceId: source.id,
                    sourceName: source.name
                )
            } catch {
                trackingErrorMessage = error.localizedDescription
                showTrackingError = true
            }
        }
    }

    private func download(_ episode: ExtensionEpisode) {
        guard let source = activeAnimeSource else {
            showExtensionsSheet = true
            return
        }
        resolvingEpisodeId = episode.id
        Task {
            defer { resolvingEpisodeId = nil }
            do {
                let jvmEp = JVMEpisodeItem(
                    url: episode.href,
                    name: episode.title ?? "Episode \(episode.displayNumber)",
                    episodeNumber: episode.number,
                    dateUpload: 0,
                    scanlator: nil
                )
                let streams = try await jvmHost.getVideoList(sourceId: source.id, episode: jvmEp)
                guard let first = streams.first else { return }
                downloads.enqueue(anime: display, episode: episode, source: first)
            } catch {
                trackingErrorMessage = error.localizedDescription
                showTrackingError = true
            }
        }
    }
}

#Preview {
    NavigationStack {
        AnimeDetailView(
            anime: Anime(
                id: 1,
                title: "Sample Anime",
                episodes: 12,
                status: "RELEASING",
                format: "TV",
                season: "FALL",
                year: 2026,
                averageScore: 81
            )
        )
        .environment(LibraryStore())
        .environment(TrackingStore())
        .environment(JVMExtensionHost())
        .environment(DownloadManager())
        .environment(HistoryStore())
    }
}
