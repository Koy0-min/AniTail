import SwiftUI

/// Browse and read manga from a connected Suwayomi / Aniyomi Bridge Server `.apk` source.
struct BridgeSourceBrowseView: View {
    let source: BridgeSource

    @Environment(SuwayomiBridgeClient.self) private var bridge
    @State private var items: [BridgeMangaItem] = []
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 112), spacing: 12)]

    var body: some View {
        Group {
            if isLoading && items.isEmpty {
                ProgressView("Loading \(source.name)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("Bridge Error", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Retry") { Task { await loadPopular() } }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(items) { manga in
                            NavigationLink {
                                BridgeMangaDetailView(manga: manga, sourceName: source.name)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HeaderAsyncImage(
                                        url: bridge.absoluteURL(path: manga.thumbnailUrl),
                                        headers: [:],
                                        contentMode: .fill
                                    )
                                    .frame(height: 165)
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))

                                    Text(manga.title)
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
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search \(source.name)…")
        .onSubmit(of: .search) { Task { await runSearch() } }
        .task(id: source.id) { await loadPopular() }
    }

    private func loadPopular() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            items = try await bridge.browse(sourceId: source.id, popular: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runSearch() async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            await loadPopular()
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            items = try await bridge.search(sourceId: source.id, query: q)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct BridgeMangaDetailView: View {
    let manga: BridgeMangaItem
    let sourceName: String

    @Environment(SuwayomiBridgeClient.self) private var bridge
    @State private var chapters: [BridgeChapterItem] = []
    @State private var isLoading = false
    @State private var resolvingIndex: Int?
    @State private var readerSession: MangaReaderSession?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    HeaderAsyncImage(
                        url: bridge.absoluteURL(path: manga.thumbnailUrl),
                        headers: [:],
                        contentMode: .fill
                    )
                    .frame(width: 84, height: 124)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(manga.title)
                            .font(.headline)
                        Label("\(sourceName) (APK Bridge)", systemImage: "server.rack")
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
                    ForEach(chapters.reversed()) { ch in
                        Button {
                            openChapter(ch)
                        } label: {
                            HStack {
                                Text(ch.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if resolvingIndex == ch.index {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(resolvingIndex != nil)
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
            chapters = try await bridge.chapters(mangaId: manga.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openChapter(_ ch: BridgeChapterItem) {
        resolvingIndex = ch.index
        Task {
            defer { resolvingIndex = nil }
            do {
                let detail = try await bridge.chapterDetail(mangaId: manga.id, chapterIndex: ch.index)
                let count = detail.pageCount ?? ch.pageCount ?? 0
                let pages = bridge.pageURLs(mangaId: manga.id, chapterIndex: ch.index, pageCount: count)
                let mappedChapter = MangaChapter(
                    number: ch.chapterNumber ?? Double(ch.index),
                    href: "bridge::\(manga.id)::\(ch.index)",
                    title: ch.name
                )
                let bridgeModule = ExtensionModule(
                    manifestURL: "bridge::\(sourceName)",
                    sourceName: sourceName,
                    scriptUrl: "",
                    asyncJS: false,
                    softsub: false,
                    scriptSource: "",
                    installedAt: Date()
                )
                let searchResult = ExtensionSearchResult(
                    title: manga.title,
                    image: bridge.absoluteURL(path: manga.thumbnailUrl)?.absoluteString,
                    href: "bridge::\(manga.id)"
                )
                readerSession = MangaReaderSession(
                    manga: searchResult,
                    module: bridgeModule,
                    chapter: mappedChapter,
                    allChapters: [mappedChapter],
                    pages: pages
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
