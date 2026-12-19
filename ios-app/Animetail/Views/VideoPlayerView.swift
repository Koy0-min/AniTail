import AVFoundation
import AVKit
import SwiftUI

/// Playback request passed into `VideoPlayerView`.
struct PlaybackSession: Identifiable {
    let id = UUID()
    let anime: Anime
    let episode: ExtensionEpisode
    let allEpisodes: [ExtensionEpisode]
    let sources: [StreamSource]
    let module: ExtensionModule
}

/// Native AVPlayer screen supporting HLS/MP4 streams with custom HTTP headers,
/// external WebVTT/SRT softsub overlay, resume from Watch History, playback speed,
/// +85s OP skip, next/previous episode, and automatic Library + Tracker syncing.
struct VideoPlayerView: View {
    let initialSession: PlaybackSession

    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(TrackingStore.self) private var tracking
    @Environment(ExtensionStore.self) private var extensions
    @Environment(HistoryStore.self) private var history

    @State private var currentEpisode: ExtensionEpisode
    @State private var currentSources: [StreamSource]
    @State private var selectedSourceIndex = 0
    @State private var player: AVPlayer?
    @State private var playbackRate: Float = 1.0
    @State private var isLoadingNext = false
    @State private var errorMessage: String?
    @State private var hasMarkedWatched = false
    @State private var timeObserverToken: Any?

    // Softsub state
    @State private var subtitleCues: [SubtitleCue] = []
    @State private var activeSubtitleText: String?
    @State private var subtitlesEnabled = true

    private let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]

    init(session: PlaybackSession) {
        self.initialSession = session
        _currentEpisode = State(initialValue: session.episode)
        _currentSources = State(initialValue: session.sources)
    }

    private var currentEpisodeIndex: Int? {
        initialSession.allEpisodes.firstIndex(where: { $0.id == currentEpisode.id })
    }

    private var hasPreviousEpisode: Bool {
        guard let idx = currentEpisodeIndex else { return false }
        return idx > 0
    }

    private var hasNextEpisode: Bool {
        guard let idx = currentEpisodeIndex else { return false }
        return idx + 1 < initialSession.allEpisodes.count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .bottom)
                        .overlay(alignment: .bottom) {
                            if subtitlesEnabled, let text = activeSubtitleText, !text.isEmpty {
                                Text(text)
                                    .font(.callout.weight(.semibold))
                                    .multilineTextAlignment(.center)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(.black.opacity(0.72))
                                    )
                                    .padding(.horizontal, 20)
                                    .padding(.bottom, 54)
                                    .allowsHitTesting(false)
                            }
                        }
                } else if isLoadingNext {
                    ProgressView("Loading episode \(currentEpisode.displayNumber)…")
                        .tint(.white)
                        .foregroundStyle(.white)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Playback error", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Retry") {
                            loadCurrentSource()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .foregroundStyle(.white)
                }
            }
            .safeAreaInset(edge: .bottom) {
                controlsBar
            }
            .navigationTitle("\(initialSession.anime.title) · Ep \(currentEpisode.displayNumber)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        saveCurrentProgress()
                        cleanupPlayer()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if !subtitleCues.isEmpty {
                            Button {
                                subtitlesEnabled.toggle()
                            } label: {
                                Image(systemName: subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble")
                            }
                        }

                        if currentSources.count > 1 {
                            Menu {
                                ForEach(Array(currentSources.enumerated()), id: \.offset) { idx, source in
                                    Button {
                                        selectedSourceIndex = idx
                                        loadCurrentSource()
                                    } label: {
                                        HStack {
                                            Text(source.quality ?? "Source \(idx + 1)")
                                            if idx == selectedSourceIndex {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Label("Source", systemImage: "tv.and.mediabox")
                            }
                        }
                    }
                }
            }
            .onAppear {
                configureAudioSession()
                loadCurrentSource()
            }
            .onDisappear {
                saveCurrentProgress()
                cleanupPlayer()
            }
        }
    }

    // MARK: - Controls bar

    private var controlsBar: some View {
        HStack(spacing: 14) {
            Button {
                switchEpisode(offset: -1)
            } label: {
                Image(systemName: "backward.end.fill")
            }
            .disabled(!hasPreviousEpisode || isLoadingNext)

            Button {
                seek(by: -10)
            } label: {
                Image(systemName: "gobackward.10")
            }

            Button {
                seek(by: 10)
            } label: {
                Image(systemName: "goforward.10")
            }

            Button {
                seek(by: 85)
            } label: {
                Text("+85s")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(.white.opacity(0.18)))
            }

            Spacer()

            Menu {
                ForEach(rates, id: \.self) { rate in
                    Button {
                        playbackRate = rate
                        player?.rate = rate
                    } label: {
                        HStack {
                            Text(String(format: "%.2gx", rate))
                            if rate == playbackRate {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Text(String(format: "%.2gx", playbackRate))
                    .font(.caption.bold())
            }

            Button {
                markCurrentEpisodeWatched()
                if hasNextEpisode {
                    switchEpisode(offset: 1)
                }
            } label: {
                Image(systemName: hasNextEpisode ? "forward.end.fill" : "checkmark.circle.fill")
            }
            .disabled(isLoadingNext)
        }
        .font(.body)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial.opacity(0.95))
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Player lifecycle

    private func configureAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    private func loadCurrentSource() {
        cleanupPlayer()
        hasMarkedWatched = false
        errorMessage = nil
        subtitleCues = []
        activeSubtitleText = nil

        guard currentSources.indices.contains(selectedSourceIndex) else {
            errorMessage = "No playable stream URL available for this episode."
            return
        }

        let source = currentSources[selectedSourceIndex]
        var options: [String: Any] = [:]
        if !source.headers.isEmpty && !source.url.isFileURL {
            options["AVURLAssetHTTPHeaderFieldsKey"] = source.headers
        }
        let asset = AVURLAsset(url: source.url, options: options)
        let item = AVPlayerItem(asset: asset)
        let avPlayer = AVPlayer(playerItem: item)
        player = avPlayer

        // Resume from Watch History if available.
        if let savedSeconds = history.savedPosition(
            animeId: initialSession.anime.id,
            episodeHref: currentEpisode.href
        ) {
            avPlayer.seek(to: CMTime(seconds: savedSeconds, preferredTimescale: 600))
        }

        // Load external WebVTT/SRT softsubs if provided by the extension.
        if let subURL = source.subtitleURL {
            Task {
                if let cues = try? await SubtitleParser.load(from: subURL, headers: source.headers) {
                    await MainActor.run {
                        subtitleCues = cues
                    }
                }
            }
        }

        // Periodic observer (0.25s) updates subtitles and tracks watch progress.
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        var lastHistoryTick: Double = 0
        timeObserverToken = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            let currentSeconds = time.seconds
            if !subtitleCues.isEmpty {
                activeSubtitleText = SubtitleParser.activeText(in: subtitleCues, at: currentSeconds)
            }

            if let duration = avPlayer.currentItem?.duration,
               duration.isNumeric,
               duration.seconds > 30 {
                if abs(currentSeconds - lastHistoryTick) >= 10 {
                    lastHistoryTick = currentSeconds
                    history.record(
                        anime: initialSession.anime,
                        episode: currentEpisode,
                        positionSeconds: currentSeconds,
                        durationSeconds: duration.seconds
                    )
                }
                if !hasMarkedWatched && (currentSeconds / duration.seconds) >= 0.85 {
                    markCurrentEpisodeWatched()
                }
            }
        }

        avPlayer.play()
        if playbackRate != 1.0 {
            avPlayer.rate = playbackRate
        }
    }

    private func saveCurrentProgress() {
        guard let player,
              let duration = player.currentItem?.duration,
              duration.isNumeric,
              duration.seconds > 10
        else { return }
        history.record(
            anime: initialSession.anime,
            episode: currentEpisode,
            positionSeconds: player.currentTime().seconds,
            durationSeconds: duration.seconds
        )
    }

    private func cleanupPlayer() {
        if let token = timeObserverToken, let player {
            player.removeTimeObserver(token)
        }
        timeObserverToken = nil
        player?.pause()
        player = nil
    }

    private func seek(by seconds: Double) {
        guard let player else { return }
        let current = player.currentTime().seconds
        let target = max(0, current + seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    private func switchEpisode(offset: Int) {
        guard let idx = currentEpisodeIndex else { return }
        let nextIdx = idx + offset
        guard initialSession.allEpisodes.indices.contains(nextIdx) else { return }

        saveCurrentProgress()
        let targetEpisode = initialSession.allEpisodes[nextIdx]
        cleanupPlayer()
        currentEpisode = targetEpisode
        isLoadingNext = true
        errorMessage = nil

        Task {
            defer { isLoadingNext = false }
            do {
                let streams = try await extensions.resolveStreams(
                    for: targetEpisode.href,
                    using: initialSession.module
                )
                currentSources = streams
                selectedSourceIndex = 0
                loadCurrentSource()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func markCurrentEpisodeWatched() {
        guard !hasMarkedWatched else { return }
        hasMarkedWatched = true

        let epNum = max(1, currentEpisode.integerNumber)
        if !library.isInLibrary(initialSession.anime.id) {
            library.add(initialSession.anime, status: .watching)
        }
        if let existing = library.entry(for: initialSession.anime.id) {
            if existing.status == .planning {
                library.setStatus(initialSession.anime.id, .watching)
            }
            if epNum > existing.episodesWatched {
                library.setEpisodesWatched(initialSession.anime.id, epNum)
            }
            if let updated = library.entry(for: initialSession.anime.id) {
                Task { await tracking.sync(updated) }
            }
        }
    }
}
