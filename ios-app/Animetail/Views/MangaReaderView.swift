import SwiftUI
import UIKit

enum ReaderBackground: String, CaseIterable, Identifiable {
    case black
    case darkGray
    case white

    var id: String { rawValue }
    var label: String {
        switch self {
        case .black: return "Pure Black"
        case .darkGray: return "Dark Gray"
        case .white: return "White"
        }
    }
    var color: Color {
        switch self {
        case .black: return .black
        case .darkGray: return Color(white: 0.14)
        case .white: return .white
        }
    }
}

struct MangaReaderSession: Identifiable {
    let id = UUID()
    let manga: ExtensionSearchResult
    let sourceId: String?
    let sourceName: String
    let chapter: MangaChapter
    let allChapters: [MangaChapter]
    let pages: [MangaPage]
}

/// Android Tachiyomi / Animetail-style manga reader supporting Webtoon (Vertical),
/// Paged RTL, and Paged LTR modes, tap-zone navigation, interactive page scrubber,
/// background color, keep-screen-on, and Prev/Next chapter switching via `JVMExtensionHost`.
struct MangaReaderView: View {
    let initialSession: MangaReaderSession

    @Environment(\.dismiss) private var dismiss
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(MangaLibraryStore.self) private var mangaLibrary

    @AppStorage("mangaReadingMode") private var readingMode = MangaReadingMode.vertical
    @AppStorage("readerBackground") private var readerBackground = ReaderBackground.black
    @AppStorage("readerShowPageNumber") private var showPageNumber = true
    @AppStorage("readerKeepScreenOn") private var keepScreenOn = true

    @State private var currentChapter: MangaChapter
    @State private var pages: [MangaPage]
    @State private var currentPageIndex = 0
    @State private var showHUD = true
    @State private var showReaderSettings = false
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
            readerBackground.color.ignoresSafeArea()

            if isLoadingChapter {
                ProgressView("Loading Chapter \(currentChapter.displayNumber)…")
                    .tint(Theme.brand)
                    .foregroundStyle(readerBackground == .white ? .black : .white)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Could not load chapter", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            } else if pages.isEmpty {
                ContentUnavailableView {
                    Label("No pages returned", systemImage: "book.closed")
                } description: {
                    Text("This extension did not return any page URLs for \(currentChapter.title ?? "this chapter").")
                } actions: {
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                readerContent
            }

            // Floating page counter when HUD is hidden (Tachiyomi-style)
            if !showHUD && showPageNumber && !pages.isEmpty {
                VStack {
                    Spacer()
                    Text("\(min(currentPageIndex + 1, pages.count)) / \(pages.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(.bottom, 10)
                }
                .allowsHitTesting(false)
            }

            if showHUD {
                hudOverlay
            }
        }
        .statusBarHidden(!showHUD)
        .sheet(isPresented: $showReaderSettings) {
            readerSettingsSheet
                .presentationDetents([.medium])
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = keepScreenOn
            markCurrentChapterRead()
        }
        .onChange(of: keepScreenOn) { _, newValue in
            UIApplication.shared.isIdleTimerDisabled = newValue
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: - Reader Body

    @ViewBuilder
    private var readerContent: some View {
        switch readingMode {
        case .vertical:
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { idx, page in
                        HeaderAsyncImage(url: page.url, headers: page.headers, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .onAppear { currentPageIndex = idx }
                    }
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
            }

        case .pagedRTL, .pagedLTR:
            let orderedPages = readingMode == .pagedRTL ? Array(pages.reversed()) : pages
            ZStack {
                TabView(selection: $currentPageIndex) {
                    ForEach(Array(orderedPages.enumerated()), id: \.element.id) { idx, page in
                        HeaderAsyncImage(url: page.url, headers: page.headers, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()

                // Tap zones: left 25% / center 50% (HUD) / right 25%
                HStack(spacing: 0) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if currentPageIndex > 0 {
                                withAnimation { currentPageIndex -= 1 }
                            }
                        }
                        .frame(maxWidth: .infinity)

                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                        }
                        .frame(maxWidth: .infinity)
                        .layoutPriority(1)

                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if currentPageIndex + 1 < orderedPages.count {
                                withAnimation { currentPageIndex += 1 }
                            }
                        }
                        .frame(maxWidth: .infinity)
                }
                .ignoresSafeArea()
            }
        }
    }

    // MARK: - Android Tachiyomi HUD

    private var hudOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.5), in: Circle())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(initialSession.manga.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(currentChapter.title ?? "Chapter \(currentChapter.displayNumber)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    showReaderSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.5), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.black.opacity(0.82))

            Spacer()

            VStack(spacing: 10) {
                if pages.count > 1 {
                    HStack(spacing: 10) {
                        Text("\(min(currentPageIndex + 1, pages.count))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 28)

                        Slider(
                            value: Binding(
                                get: { Double(currentPageIndex) },
                                set: { currentPageIndex = Int($0) }
                            ),
                            in: 0...Double(max(pages.count - 1, 1)),
                            step: 1
                        )
                        .tint(Theme.brand)

                        Text("\(pages.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 28)
                    }
                }

                HStack {
                    Button {
                        Task { await switchChapter(offset: -1) }
                    } label: {
                        Label("Prev Ch.", systemImage: "chevron.left")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(hasPreviousChapter ? .white : .gray)
                    }
                    .disabled(!hasPreviousChapter)

                    Spacer()

                    Menu {
                        ForEach(MangaReadingMode.allCases) { mode in
                            Button {
                                readingMode = mode
                            } label: {
                                Label(mode.label, systemImage: mode.systemImage)
                            }
                        }
                    } label: {
                        Label(readingMode.label, systemImage: readingMode.systemImage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.18), in: Capsule())
                    }

                    Spacer()

                    Button {
                        Task { await switchChapter(offset: 1) }
                    } label: {
                        Label("Next Ch.", systemImage: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(hasNextChapter ? .white : .gray)
                    }
                    .disabled(!hasNextChapter)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(.black.opacity(0.85))
        }
    }

    private var readerSettingsSheet: some View {
        NavigationStack {
            Form {
                Section("Reading Mode") {
                    Picker("Mode", selection: $readingMode) {
                        ForEach(MangaReadingMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("Display") {
                    Picker("Background", selection: $readerBackground) {
                        ForEach(ReaderBackground.allCases) { bg in
                            Text(bg.label).tag(bg)
                        }
                    }
                    Toggle("Show Page Number", isOn: $showPageNumber)
                    Toggle("Keep Screen On", isOn: $keepScreenOn)
                }
            }
            .navigationTitle("Reader Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showReaderSettings = false }
                }
            }
        }
    }

    // MARK: - Chapter Switching

    @MainActor
    private func switchChapter(offset: Int) async {
        guard let idx = chapterIndex else { return }
        let nextIdx = idx + offset
        guard initialSession.allChapters.indices.contains(nextIdx) else { return }
        guard let sourceId = initialSession.sourceId else { return }

        let target = initialSession.allChapters[nextIdx]
        isLoadingChapter = true
        errorMessage = nil
        defer { isLoadingChapter = false }

        do {
            let jvmCh = JVMChapterItem(
                url: target.href,
                name: target.title ?? "Chapter \(target.displayNumber)",
                chapterNumber: target.number,
                dateUpload: 0,
                scanlator: nil
            )
            let loadedPages = try await jvmHost.getPageList(sourceId: sourceId, chapter: jvmCh)
            currentChapter = target
            pages = loadedPages
            currentPageIndex = 0
            markCurrentChapterRead()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func markCurrentChapterRead() {
        mangaLibrary.markChapterRead(
            result: initialSession.manga,
            sourceId: initialSession.sourceId ?? initialSession.sourceName,
            sourceName: initialSession.sourceName,
            chapter: currentChapter
        )
    }
}
