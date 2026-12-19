import SwiftUI

/// Manga detail & chapter list loaded from an installed JS extension.
struct MangaDetailView: View {
    let manga: ExtensionSearchResult
    let module: ExtensionModule

    @Environment(ExtensionStore.self) private var extensions
    @Environment(MangaLibraryStore.self) private var mangaLibrary

    @State private var chapters: [MangaChapter] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var newestFirst = true
    @State private var resolvingChapterId: String?
    @State private var activeReader: MangaReaderSession?
    @State private var showErrorAlert = false
    @State private var alertMessage = ""

    private var isSaved: Bool {
        mangaLibrary.isSaved(moduleId: module.id, href: manga.href)
    }

    private var displayedChapters: [MangaChapter] {
        newestFirst ? chapters.reversed() : chapters
    }

    private var nextChapterToRead: MangaChapter? {
        guard !chapters.isEmpty else { return nil }
        if let unread = chapters.first(where: {
            !mangaLibrary.isChapterRead(moduleId: module.id, mangaHref: manga.href, chapterHref: $0.href)
        }) {
            return unread
        }
        return chapters.last
    }

    private var coverHeaders: [String: String] {
        module.baseUrl.map { ["Referer": $0] } ?? [:]
    }

    var body: some View {
        List {
            headerSection
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

            chaptersSection
        }
        .navigationTitle(manga.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(module.id)-\(manga.href)") {
            await loadChapters()
        }
        .fullScreenCover(item: $activeReader) { session in
            MangaReaderView(initialSession: session)
        }
        .alert("Manga Reader", isPresented: $showErrorAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                HeaderAsyncImage(url: manga.imageURL, headers: coverHeaders, contentMode: .fill)
                    .frame(width: 100, height: 148)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))

                VStack(alignment: .leading, spacing: 8) {
                    Text(manga.title)
                        .font(.headline)
                        .lineLimit(4)

                    Label(module.sourceName, systemImage: "puzzlepiece.extension")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !chapters.isEmpty {
                        Text("\(chapters.count) chapter\(chapters.count == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 12) {
                Button {
                    if let target = nextChapterToRead {
                        openChapter(target)
                    }
                } label: {
                    if resolvingChapterId != nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else if let next = nextChapterToRead {
                        Label("Read Ch. \(next.displayNumber)", systemImage: "book.fill")
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("Read", systemImage: "book.fill")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(nextChapterToRead == nil || resolvingChapterId != nil)

                Button {
                    mangaLibrary.toggleSave(result: manga, module: module)
                } label: {
                    Label(isSaved ? "Saved" : "Save", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .padding()
    }

    private var chaptersSection: some View {
        Section {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading chapters…")
                        .foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button("Retry") {
                        Task { await loadChapters() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if chapters.isEmpty {
                Text("No chapters found on \(module.sourceName).")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(displayedChapters) { chapter in
                    let isRead = mangaLibrary.isChapterRead(
                        moduleId: module.id,
                        mangaHref: manga.href,
                        chapterHref: chapter.href
                    )
                    Button {
                        openChapter(chapter)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chapter.title?.isEmpty == false ? chapter.title! : "Chapter \(chapter.displayNumber)")
                                    .font(.subheadline.weight(isRead ? .regular : .medium))
                                    .foregroundStyle(isRead ? .secondary : .primary)
                                Text("Ch. \(chapter.displayNumber)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if resolvingChapterId == chapter.id {
                                ProgressView()
                            } else if isRead {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.brand)
                            }
                        }
                    }
                    .disabled(resolvingChapterId != nil)
                }
            }
        } header: {
            HStack {
                Text("Chapters")
                Spacer()
                if chapters.count > 1 {
                    Button {
                        newestFirst.toggle()
                    } label: {
                        Label(newestFirst ? "Newest" : "Oldest", systemImage: "arrow.up.arrow.down")
                            .font(.caption)
                    }
                }
            }
        }
    }

    private func loadChapters() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            chapters = try await extensions.chapters(for: manga.href, using: module)
        } catch {
            errorMessage = error.localizedDescription
            chapters = []
        }
    }

    private func openChapter(_ chapter: MangaChapter) {
        resolvingChapterId = chapter.id
        Task {
            defer { resolvingChapterId = nil }
            do {
                let pages = try await extensions.pages(for: chapter.href, using: module)
                activeReader = MangaReaderSession(
                    manga: manga,
                    module: module,
                    chapter: chapter,
                    allChapters: chapters,
                    pages: pages
                )
            } catch {
                alertMessage = error.localizedDescription
                showErrorAlert = true
            }
        }
    }
}
