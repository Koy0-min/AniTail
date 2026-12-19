import SwiftUI
import UIKit

enum ReaderBackground: String, CaseIterable, Identifiable {
    case black
    case darkGray
    case white
    case sepia

    var id: String { rawValue }
    var label: String {
        switch self {
        case .black: return "Pure Black"
        case .darkGray: return "Dark Gray"
        case .white: return "White"
        case .sepia: return "Sepia"
        }
    }
    var color: Color {
        switch self {
        case .black: return .black
        case .darkGray: return Color(white: 0.14)
        case .white: return .white
        case .sepia: return Color(red: 0.95, green: 0.91, blue: 0.82)
        }
    }
}

enum ReaderTapZoneMode: String, CaseIterable, Identifiable {
    case defaultZones
    case lShaped
    case kindle
    case disabled

    var id: String { rawValue }
    var label: String {
        switch self {
        case .defaultZones: return "Default (Left / Center / Right)"
        case .lShaped: return "L-Shaped"
        case .kindle: return "Kindle (Right = Next)"
        case .disabled: return "Disabled (Tap = Menu)"
        }
    }
}

enum ReaderColorFilter: String, CaseIterable, Identifiable {
    case none
    case warmAmber
    case sepiaTint
    case grayscale
    case invert

    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "None"
        case .warmAmber: return "Warm Amber (Eye Care)"
        case .sepiaTint: return "Sepia Tint"
        case .grayscale: return "Grayscale"
        case .invert: return "Invert (Dark Mode)"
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

/// Full-featured Android Tachiyomi / Mihon / Animetail-style manga reader:
/// - 4 Reading Modes: Webtoon (Long Strip), Continuous Vertical, Paged RTL, Paged LTR
/// - Pinch-to-zoom (up to 4x) & double-tap zoom on paged views
/// - Configurable Tap Zones (Default / L-Shaped / Kindle / Disabled) + Invert Tap Zones
/// - Color Filters (Warm Amber, Sepia, Grayscale, Invert Dark Mode) + Night Brightness Dimmer
/// - Webtoon side padding, Chapter List Drawer, End-of-Chapter Next Banner, Keep Screen On.
struct MangaReaderView: View {
    let initialSession: MangaReaderSession

    @Environment(\.dismiss) private var dismiss
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(MangaLibraryStore.self) private var mangaLibrary

    // Persisted Tachiyomi/Animetail Reader Preferences
    @AppStorage("mangaReadingMode") private var readingMode = MangaReadingMode.vertical
    @AppStorage("readerBackground") private var readerBackground = ReaderBackground.black
    @AppStorage("readerTapZoneMode") private var tapZoneMode = ReaderTapZoneMode.defaultZones
    @AppStorage("readerInvertTapZones") private var invertTapZones = false
    @AppStorage("readerShowPageNumber") private var showPageNumber = true
    @AppStorage("readerKeepScreenOn") private var keepScreenOn = true
    @AppStorage("readerWebtoonPadding") private var webtoonPadding: Double = 0
    @AppStorage("readerColorFilter") private var colorFilter = ReaderColorFilter.none
    @AppStorage("readerCustomDimmer") private var customDimmer: Double = 0
    @AppStorage("readerDoubleTapZoom") private var doubleTapZoom = true

    @State private var currentChapter: MangaChapter
    @State private var pages: [MangaPage]
    @State private var currentPageIndex = 0
    @State private var showHUD = true
    @State private var showReaderSettings = false
    @State private var showChapterDrawer = false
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

    private var nextChapter: MangaChapter? {
        guard let idx = chapterIndex, idx + 1 < initialSession.allChapters.count else { return nil }
        return initialSession.allChapters[idx + 1]
    }

    var body: some View {
        ZStack {
            readerBackground.color.ignoresSafeArea()

            if isLoadingChapter {
                ProgressView("Loading Chapter \(currentChapter.displayNumber)…")
                    .tint(Theme.brand)
                    .foregroundStyle(readerBackground == .white || readerBackground == .sepia ? .black : .white)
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
                    .saturation(colorFilter == .grayscale ? 0 : 1)
                    .colorInvert(enabled: colorFilter == .invert)
            }

            // Warm Amber / Sepia tint overlay
            if colorFilter == .warmAmber {
                Color.orange.opacity(0.18)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            } else if colorFilter == .sepiaTint {
                Color(red: 0.45, green: 0.3, blue: 0.1).opacity(0.22)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            // Custom night-reading brightness dimmer overlay
            if customDimmer > 0.01 {
                Color.black.opacity(customDimmer)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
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
                        .background(.black.opacity(0.62), in: Capsule())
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
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showChapterDrawer) {
            chapterDrawerSheet
                .presentationDetents([.medium, .large])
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

    // MARK: - Reader Content

    @ViewBuilder
    private var readerContent: some View {
        switch readingMode {
        case .vertical, .continuousVertical:
            let pageSpacing: CGFloat = readingMode == .continuousVertical ? 14 : 0
            ScrollView {
                LazyVStack(spacing: pageSpacing) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { idx, page in
                        HeaderAsyncImage(url: page.url, headers: page.headers, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, CGFloat(webtoonPadding))
                            .onAppear { currentPageIndex = idx }
                    }

                    // Tachiyomi-style End of Chapter transition card
                    endOfChapterBanner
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
                        ZoomableReaderPage(
                            url: page.url,
                            headers: page.headers,
                            doubleTapEnabled: doubleTapZoom
                        )
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()

                tapZoneOverlay(pageCount: orderedPages.count)
            }
        }
    }

    private var endOfChapterBanner: some View {
        VStack(spacing: 12) {
            Text("Finished Chapter \(currentChapter.displayNumber)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(readerBackground == .white || readerBackground == .sepia ? .black : .white)

            if let next = nextChapter {
                Button {
                    Task { await switchChapter(offset: 1) }
                } label: {
                    Label("Next: \(next.title ?? "Chapter \(next.displayNumber)")", systemImage: "arrow.right.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Theme.brand, in: Capsule())
                        .foregroundStyle(.white)
                }
            } else {
                Text("No next chapter available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    @ViewBuilder
    private func tapZoneOverlay(pageCount: Int) -> some View {
        switch tapZoneMode {
        case .disabled:
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                }
                .ignoresSafeArea()

        case .defaultZones, .lShaped, .kindle:
            HStack(spacing: 0) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        let goForward = tapZoneMode == .kindle ? false : invertTapZones
                        stepPage(forward: goForward, pageCount: pageCount)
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
                        let goForward = tapZoneMode == .kindle ? true : !invertTapZones
                        stepPage(forward: goForward, pageCount: pageCount)
                    }
                    .frame(maxWidth: .infinity)
            }
            .ignoresSafeArea()
        }
    }

    private func stepPage(forward: Bool, pageCount: Int) {
        if forward {
            if currentPageIndex + 1 < pageCount {
                withAnimation { currentPageIndex += 1 }
            }
        } else {
            if currentPageIndex > 0 {
                withAnimation { currentPageIndex -= 1 }
            }
        }
    }

    // MARK: - Android Tachiyomi HUD

    private var hudOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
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

                if initialSession.allChapters.count > 1 {
                    Button {
                        showChapterDrawer = true
                    } label: {
                        Image(systemName: "list.bullet")
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.black.opacity(0.5), in: Circle())
                    }
                    .accessibilityLabel("Chapters")
                }

                Button {
                    showReaderSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.5), in: Circle())
                }
                .accessibilityLabel("Reader Settings")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.black.opacity(0.84))

            Spacer()

            VStack(spacing: 10) {
                if pages.count > 1 {
                    HStack(spacing: 10) {
                        Text("\(min(currentPageIndex + 1, pages.count))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 30)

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
                            .frame(width: 30)
                    }
                }

                HStack {
                    Button {
                        Task { await switchChapter(offset: -1) }
                    } label: {
                        Label("Prev", systemImage: "chevron.left")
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
                        Label(readingMode.shortLabel, systemImage: readingMode.systemImage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.18), in: Capsule())
                    }

                    Menu {
                        ForEach(ReaderColorFilter.allCases) { filter in
                            Button {
                                colorFilter = filter
                            } label: {
                                HStack {
                                    Text(filter.label)
                                    if colorFilter == filter { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: colorFilter == .none ? "circle.lefthalf.filled" : "wand.and.stars")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.18), in: Capsule())
                    }

                    Spacer()

                    Button {
                        Task { await switchChapter(offset: 1) }
                    } label: {
                        Label("Next", systemImage: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(hasNextChapter ? .white : .gray)
                    }
                    .disabled(!hasNextChapter)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(.black.opacity(0.86))
        }
    }

    // MARK: - In-Reader Settings Sheet (Tachiyomi / Mihon style)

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

                Section("Navigation & Zoom") {
                    Picker("Tap Zones", selection: $tapZoneMode) {
                        ForEach(ReaderTapZoneMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    Toggle("Invert Tap Zones", isOn: $invertTapZones)
                    Toggle("Double-Tap to Zoom (Paged)", isOn: $doubleTapZoom)
                }

                Section("Display & Webtoon") {
                    Picker("Background", selection: $readerBackground) {
                        ForEach(ReaderBackground.allCases) { bg in
                            Text(bg.label).tag(bg)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Webtoon Side Padding: \(Int(webtoonPadding)) pt")
                        Slider(value: $webtoonPadding, in: 0...48, step: 4)
                            .tint(Theme.brand)
                    }
                    Toggle("Show Page Number", isOn: $showPageNumber)
                    Toggle("Keep Screen On", isOn: $keepScreenOn)
                }

                Section("Color Filter & Night Dimmer") {
                    Picker("Color Filter", selection: $colorFilter) {
                        ForEach(ReaderColorFilter.allCases) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Custom Brightness Dimmer: \(Int(customDimmer * 100))%")
                        Slider(value: $customDimmer, in: 0...0.75, step: 0.05)
                            .tint(Theme.brand)
                    }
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

    // MARK: - Chapter Drawer

    private var chapterDrawerSheet: some View {
        NavigationStack {
            List(initialSession.allChapters) { ch in
                Button {
                    showChapterDrawer = false
                    if let targetIdx = initialSession.allChapters.firstIndex(where: { $0.id == ch.id }),
                       let curIdx = chapterIndex,
                       targetIdx != curIdx {
                        Task { await switchChapter(offset: targetIdx - curIdx) }
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ch.title ?? "Chapter \(ch.displayNumber)")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text("Ch. \(ch.displayNumber)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if ch.id == currentChapter.id {
                            Image(systemName: "book.fill")
                                .foregroundStyle(Theme.brand)
                        }
                    }
                }
                .foregroundStyle(.primary)
            }
            .navigationTitle("Chapters (\(initialSession.allChapters.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showChapterDrawer = false }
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

// MARK: - Pinch-to-Zoom & Double-Tap Page View

private struct ZoomableReaderPage: View {
    let url: URL
    let headers: [String: String]
    let doubleTapEnabled: Bool

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        HeaderAsyncImage(url: url, headers: headers, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * value, 1.0), 4.0)
                    }
                    .onEnded { _ in
                        lastScale = scale
                        if scale <= 1.02 {
                            withAnimation(.spring(response: 0.25)) {
                                scale = 1.0
                                lastScale = 1.0
                                offset = .zero
                                lastOffset = .zero
                            }
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        guard scale > 1.05 else { return }
                        offset = CGSize(
                            width: lastOffset.width + value.translation.width,
                            height: lastOffset.height + value.translation.height
                        )
                    }
                    .onEnded { _ in
                        guard scale > 1.05 else { return }
                        lastOffset = offset
                    }
            )
            .onTapGesture(count: 2) {
                guard doubleTapEnabled else { return }
                withAnimation(.spring(response: 0.25)) {
                    if scale > 1.1 {
                        scale = 1.0
                        lastScale = 1.0
                        offset = .zero
                        lastOffset = .zero
                    } else {
                        scale = 2.4
                        lastScale = 2.4
                    }
                }
            }
    }
}

private extension View {
    @ViewBuilder
    func colorInvert(enabled: Bool) -> some View {
        if enabled {
            self.colorInvert()
        } else {
            self
        }
    }
}
