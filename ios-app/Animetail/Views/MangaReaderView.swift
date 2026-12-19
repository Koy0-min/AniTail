import SwiftUI

struct MangaReaderSession: Identifiable {
    let id = UUID()
    let manga: ExtensionSearchResult
    let module: ExtensionModule
    let chapter: MangaChapter
    let allChapters: [MangaChapter]
    let pages: [MangaPage]
}

/// Native SwiftUI manga reader supporting Vertical (Webtoon), Paged RTL, and
/// Paged LTR modes, custom-header page loading, pinch-to-zoom, and chapter switching.
struct MangaReaderView: View {
    let initialSession: MangaReaderSession

    @Environment(\.dismiss) private var dismiss
    @Environment(ExtensionStore.self) private var extensions
    @Environment(MangaLibraryStore.self) private var mangaLibrary
    @AppStorage("mangaReadingMode") private var readingMode = MangaReadingMode.vertical

    @State private var currentChapter: MangaChapter
    @State private var pages: [MangaPage]
    @State private var currentPageIndex = 0
    @State private var showHUD = true
    @State private var isLoadingChapter = false
    @State private var errorMessage: String?

    init(initialSession: MangaReaderSession) {
        self.initialSession = initialSession
        _currentChapter = State(initialValue: initialSession.chapter)
        _pages = State(initialValue: initialSession.pages)
    }

    private var chapterIndex: Int? {
        initialSession.allChapters.firstIndex(where: { $0.id == currentChapter.id })
    }

    private var hasPreviousChapter: Bool {
        guard let idx = chapterIndex else { return false }
        return idx > 0
    }

    private var hasNextChapter: Bool {
        guard let idx = chapterIndex else { return false }
        return idx + 1 < initialSession.allChapters.count
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoadingChapter {
                ProgressView("Loading Chapter \(currentChapter.displayNumber)…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Could not load chapter", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                .foregroundStyle(.white)
            } else if pages.isEmpty {
                ContentUnavailableView {
                    Label("No pages found", systemImage: "doc.questionmark")
                }
                .foregroundStyle(.white)
            } else {
                readerContent
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showHUD.toggle()
                        }
                    }
            }

            if showHUD {
                VStack {
                    topHUD
                    Spacer()
                    bottomHUD
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showHUD)
        .onChange(of: currentPageIndex) { _, newIndex in
            if !pages.isEmpty && newIndex >= pages.count - 1 {
                markCurrentRead()
            }
        }
    }

    // MARK: - Reader Modes

    @ViewBuilder
    private var readerContent: some View {
        switch readingMode {
        case .vertical:
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(pages) { page in
                            ZoomablePageView(page: page)
                                .id(page.index)
                                .onAppear {
                                    currentPageIndex = page.index
                                }
                        }

                        if hasNextChapter {
                            Button {
                                markCurrentRead()
                                switchChapter(offset: 1)
                            } label: {
                                Label("Next Chapter", systemImage: "arrow.right.circle.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding()
                            }
                            .buttonStyle(.borderedProminent)
                            .padding(24)
                        }
                    }
                }
                .onChange(of: currentPageIndex) { _, _ in
                    // Tracked passively on scroll.
                }
            }

        case .pagedLTR, .pagedRTL:
            let ordered = readingMode == .pagedRTL ? Array(pages.reversed()) : pages
            TabView(selection: $currentPageIndex) {
                ForEach(ordered) { page in
                    ZoomablePageView(page: page)
                        .tag(page.index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    // MARK: - HUD

    private var topHUD: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .padding(10)
                    .background(Circle().fill(.ultraThinMaterial))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(initialSession.manga.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("Chapter \(currentChapter.displayNumber)")
                    .font(.subheadline.bold())
                    .lineLimit(1)
            }

            Spacer()

            Menu {
                Picker("Reading Mode", selection: $readingMode) {
                    ForEach(MangaReadingMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.systemImage).tag(mode)
                    }
                }
            } label: {
                Image(systemName: readingMode.systemImage)
                    .font(.headline)
                    .padding(10)
                    .background(Circle().fill(.ultraThinMaterial))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(.black.opacity(0.75))
        .environment(\.colorScheme, .dark)
    }

    private var bottomHUD: some View {
        VStack(spacing: 8) {
            if pages.count > 1 {
                HStack(spacing: 12) {
                    Text("\(min(currentPageIndex + 1, pages.count)) / \(pages.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)

                    Slider(
                        value: Binding(
                            get: { Double(currentPageIndex) },
                            set: { currentPageIndex = Int($0.rounded()) }
                        ),
                        in: 0...Double(max(0, pages.count - 1)),
                        step: 1
                    )
                    .tint(Theme.brand)
                }
            }

            HStack {
                Button {
                    switchChapter(offset: -1)
                } label: {
                    Label("Prev", systemImage: "chevron.left")
                        .font(.subheadline)
                }
                .disabled(!hasPreviousChapter || isLoadingChapter)

                Spacer()

                Button {
                    markCurrentRead()
                } label: {
                    Label("Mark Read", systemImage: "checkmark.circle")
                        .font(.subheadline)
                }

                Spacer()

                Button {
                    markCurrentRead()
                    switchChapter(offset: 1)
                } label: {
                    Label("Next", systemImage: "chevron.right")
                        .font(.subheadline)
                }
                .disabled(!hasNextChapter || isLoadingChapter)
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(.black.opacity(0.75))
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Navigation & Progress

    private func markCurrentRead() {
        mangaLibrary.markChapterRead(
            result: initialSession.manga,
            module: initialSession.module,
            chapter: currentChapter
        )
    }

    private func switchChapter(offset: Int) {
        guard let idx = chapterIndex else { return }
        let targetIdx = idx + offset
        guard initialSession.allChapters.indices.contains(targetIdx) else { return }

        let next = initialSession.allChapters[targetIdx]
        currentChapter = next
        currentPageIndex = 0
        isLoadingChapter = true
        errorMessage = nil

        Task {
            defer { isLoadingChapter = false }
            do {
                pages = try await extensions.pages(for: next.href, using: initialSession.module)
            } catch {
                errorMessage = error.localizedDescription
                pages = []
            }
        }
    }
}

private struct ZoomablePageView: View {
    let page: MangaPage

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        HeaderAsyncImage(url: page.url, headers: page.headers, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .scaleEffect(scale)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * value, 1.0), 4.0)
                    }
                    .onEnded { _ in
                        lastScale = scale
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    scale = scale > 1.0 ? 1.0 : 2.0
                    lastScale = scale
                }
            }
    }
}
