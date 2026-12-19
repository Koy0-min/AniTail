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
    let sourceId: String?
    let sourceName: String
}

/// Android Aniyomi / mpv-style fullscreen video player with auto-hiding HUD,
/// double-tap ±10s seek, lock screen, quality/server switcher, configurable
/// Skip OP (+85s), speed control, aspect resize, softsub overlay, and
/// Prev/Next episode resolution through `JVMExtensionHost`.
struct VideoPlayerView: View {
    let initialSession: PlaybackSession

    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(TrackingStore.self) private var tracking
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(HistoryStore.self) private var history

    @AppStorage("playerDefaultSpeed") private var defaultSpeed: Double = 1.0
    @AppStorage("playerSkipSeconds") private var skipSeconds: Int = 85
    @AppStorage("playerAutoNext") private var autoNext: Bool = true
    @AppStorage("playerSubtitleSize") private var subtitleSize: Double = 18

    @State private var currentEpisode: ExtensionEpisode
    @State private var currentSources: [StreamSource]
    @State private var selectedSourceIndex = 0
    @State private var player: AVPlayer?
    @State private var isPlaying = true
    @State private var playbackRate: Float = 1.0
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing = false
    @State private var showHUD = true
    @State private var isLocked = false
    @State private var fillAspect = false
    @State private var seekFeedback: String?
    @State private var isLoadingNext = false
    @State private var errorMessage: String?
    @State private var hasMarkedWatched = false
    @State private var timeObserverToken: Any?
    @State private var hideHUDTask: Task<Void, Never>?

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

    private var activeSource: StreamSource? {
        guard currentSources.indices.contains(selectedSourceIndex) else { return currentSources.first }
        return currentSources[selectedSourceIndex]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player {
                PlayerLayerView(player: player, fillAspect: fillAspect)
                    .ignoresSafeArea()
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Playback Error", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                .preferredColorScheme(.dark)
            } else {
                ProgressView("Loading stream…")
                    .tint(.white)
                    .foregroundStyle(.white)
            }

            // Gesture zones: left double-tap (-10s), center tap (toggle HUD), right double-tap (+10s)
            if !isLocked {
                HStack(spacing: 0) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { seek(by: -10, label: "-10s") }
                        .onTapGesture(count: 1) { toggleHUD() }

                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(count: 1) { toggleHUD() }

                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { seek(by: 10, label: "+10s") }
                        .onTapGesture(count: 1) { toggleHUD() }
                }
                .ignoresSafeArea()
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { toggleHUD() }
                    .ignoresSafeArea()
            }

            // Softsub overlay
            if subtitlesEnabled, let activeSubtitleText, !activeSubtitleText.isEmpty {
                VStack {
                    Spacer()
                    Text(activeSubtitleText)
                        .font(.system(size: subtitleSize, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.bottom, showHUD ? 116 : 28)
                        .padding(.horizontal, 24)
                }
                .allowsHitTesting(false)
            }

            // Double-tap seek feedback pill
            if let seekFeedback {
                Text(seekFeedback)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.75), in: Capsule())
                    .transition(.opacity)
            }

            if isLoadingNext {
                ProgressView("Loading episode…")
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }

            if showHUD {
                if isLocked {
                    lockedHUD
                } else {
                    fullHUD
                }
            }
        }
        .statusBarHidden(!showHUD)
        .persistentSystemOverlays(showHUD ? .automatic : .hidden)
        .task {
            playbackRate = Float(defaultSpeed)
            configureAudioSession()
            await loadActiveSource()
            scheduleHUDHide()
        }
        .onDisappear {
            saveWatchProgress()
            tearDownPlayer()
        }
    }

    // MARK: - HUD (Android Aniyomi / mpv style)

    private var lockedHUD: some View {
        VStack {
            HStack {
                Button {
                    isLocked = false
                    scheduleHUDHide()
                } label: {
                    Label("Unlock", systemImage: "lock.open.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.7), in: Capsule())
                }
                Spacer()
            }
            .padding()
            Spacer()
        }
    }

    private var fullHUD: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.45), in: Circle())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(initialSession.anime.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("Ep \(currentEpisode.displayNumber) · \(initialSession.sourceName)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }

                Spacer()

                if currentSources.count > 1 {
                    Menu {
                        ForEach(Array(currentSources.enumerated()), id: \.offset) { idx, src in
                            Button {
                                selectedSourceIndex = idx
                                Task { await loadActiveSource() }
                            } label: {
                                HStack {
                                    Text(src.quality ?? "Server \(idx + 1)")
                                    if idx == selectedSourceIndex {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(activeSource?.quality ?? "Quality")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                }

                if !subtitleCues.isEmpty {
                    Button {
                        subtitlesEnabled.toggle()
                        scheduleHUDHide()
                    } label: {
                        Image(systemName: subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble")
                            .foregroundStyle(subtitlesEnabled ? Theme.brand : .white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                }

                Button {
                    isLocked = true
                    showHUD = false
                } label: {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.45), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .background(
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
            )

            Spacer()

            // Center transport controls
            HStack(spacing: 44) {
                Button {
                    seek(by: -10, label: "-10s")
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                }

                Button {
                    togglePlayPause()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 36, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 68, height: 68)
                        .background(.black.opacity(0.55), in: Circle())
                }

                Button {
                    seek(by: 10, label: "+10s")
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }

            Spacer()

            // Bottom scrubber + Android Aniyomi controls
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Text(formatTime(currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 48, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { duration > 0 ? min(currentTime, duration) : 0 },
                            set: { newVal in
                                currentTime = newVal
                                isScrubbing = true
                            }
                        ),
                        in: 0...max(duration, 1),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                player?.seek(to: CMTime(seconds: currentTime, preferredTimescale: 600))
                                scheduleHUDHide()
                            }
                        }
                    )
                    .tint(Theme.brand)

                    Text(formatTime(duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 48, alignment: .trailing)
                }

                HStack(spacing: 12) {
                    Button {
                        seek(by: Double(skipSeconds), label: "+\(skipSeconds)s OP")
                    } label: {
                        Label("+\(skipSeconds)s", systemImage: "forward.frame.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Theme.brand.opacity(0.85), in: Capsule())
                    }

                    Menu {
                        ForEach(rates, id: \.self) { rate in
                            Button("\(String(format: "%.2g", rate))x") {
                                playbackRate = rate
                                if isPlaying { player?.rate = rate }
                            }
                        }
                    } label: {
                        Text("\(String(format: "%.2g", playbackRate))x")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.18), in: Capsule())
                    }

                    Button {
                        fillAspect.toggle()
                        scheduleHUDHide()
                    } label: {
                        Image(systemName: fillAspect ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.white.opacity(0.18), in: Circle())
                    }

                    Spacer()

                    if hasPreviousEpisode {
                        Button {
                            Task { await switchEpisode(offset: -1) }
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.body)
                                .foregroundStyle(.white)
                                .padding(8)
                                .background(.white.opacity(0.18), in: Circle())
                        }
                    }

                    if hasNextEpisode {
                        Button {
                            Task { await switchEpisode(offset: 1) }
                        } label: {
                            Label("Next", systemImage: "forward.end.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.22), in: Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 20)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
            )
        }
    }

    // MARK: - Playback Engine

    private func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    @MainActor
    private func loadActiveSource() async {
        tearDownPlayer()
        guard let source = activeSource else {
            errorMessage = "No playable video stream was returned for this episode."
            return
        }

        let options: [String: Any] = source.headers.isEmpty
            ? [:]
            : ["AVURLAssetHTTPHeaderFieldsKey": source.headers]
        let asset = AVURLAsset(url: source.url, options: options)
        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        self.player = newPlayer

        if let saved = history.savedPosition(animeId: initialSession.anime.id, episodeHref: currentEpisode.href),
           saved > 10 {
            await newPlayer.seek(to: CMTime(seconds: saved, preferredTimescale: 600))
        }

        newPlayer.play()
        newPlayer.rate = playbackRate
        isPlaying = true

        if let subURL = source.subtitleURL {
            Task {
                if let loaded = try? await SubtitleParser.load(from: subURL, headers: source.headers) {
                    await MainActor.run { subtitleCues = loaded }
                }
            }
        } else {
            subtitleCues = []
            activeSubtitleText = nil
        }

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserverToken = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            let secs = time.seconds
            guard secs.isFinite else { return }
            if !isScrubbing { currentTime = secs }
            if let dur = newPlayer.currentItem?.duration.seconds, dur.isFinite, dur > 0 {
                duration = dur
                if !hasMarkedWatched && secs / dur >= 0.85 {
                    hasMarkedWatched = true
                    markEpisodeWatched()
                }
                if autoNext && hasNextEpisode && secs >= dur - 0.5 {
                    Task { await switchEpisode(offset: 1) }
                }
            }
            if subtitlesEnabled && !subtitleCues.isEmpty {
                activeSubtitleText = SubtitleParser.activeText(in: subtitleCues, at: secs)
            } else {
                activeSubtitleText = nil
            }
        }
    }

    private func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            player.rate = playbackRate
            isPlaying = true
        }
        scheduleHUDHide()
    }

    private func seek(by seconds: Double, label: String) {
        guard let player else { return }
        let target = max(0, min(currentTime + seconds, duration > 0 ? duration : currentTime + seconds))
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        withAnimation(.easeInOut(duration: 0.15)) { seekFeedback = label }
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { seekFeedback = nil }
            }
        }
        scheduleHUDHide()
    }

    private func toggleHUD() {
        withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
        if showHUD { scheduleHUDHide() }
    }

    private func scheduleHUDHide() {
        hideHUDTask?.cancel()
        hideHUDTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if isPlaying && !isScrubbing {
                    withAnimation(.easeInOut(duration: 0.25)) { showHUD = false }
                }
            }
        }
    }

    @MainActor
    private func switchEpisode(offset: Int) async {
        guard let idx = currentEpisodeIndex else { return }
        let nextIdx = idx + offset
        guard initialSession.allEpisodes.indices.contains(nextIdx) else { return }
        saveWatchProgress()
        let nextEp = initialSession.allEpisodes[nextIdx]

        guard let sourceId = initialSession.sourceId else { return }
        isLoadingNext = true
        defer { isLoadingNext = false }

        do {
            let jvmEp = JVMEpisodeItem(
                url: nextEp.href,
                name: nextEp.title ?? "Episode \(nextEp.displayNumber)",
                episodeNumber: nextEp.number,
                dateUpload: 0,
                scanlator: nil
            )
            let resolved = try await jvmHost.getVideoList(sourceId: sourceId, episode: jvmEp)
            guard !resolved.isEmpty else { return }
            currentEpisode = nextEp
            currentSources = resolved
            selectedSourceIndex = 0
            hasMarkedWatched = false
            await loadActiveSource()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func markEpisodeWatched() {
        let epInt = max(1, currentEpisode.integerNumber)
        if !library.isInLibrary(initialSession.anime.id) {
            library.add(initialSession.anime, status: .watching)
        }
        library.setEpisodesWatched(initialSession.anime.id, epInt)
        if let updated = library.entry(for: initialSession.anime.id) {
            Task {
                await tracking.sync(updated)
            }
        }
    }

    private func saveWatchProgress() {
        guard currentTime > 3 else { return }
        history.record(
            anime: initialSession.anime,
            episode: currentEpisode,
            positionSeconds: currentTime,
            durationSeconds: duration
        )
    }

    private func tearDownPlayer() {
        hideHUDTask?.cancel()
        if let token = timeObserverToken, let player {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        player?.pause()
        player = nil
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let fillAspect: Bool

    func makeUIView(context: Context) -> PlayerContainerUIView {
        let v = PlayerContainerUIView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = fillAspect ? .resizeAspectFill : .resizeAspect
        return v
    }

    func updateUIView(_ uiView: PlayerContainerUIView, context: Context) {
        uiView.playerLayer.player = player
        uiView.playerLayer.videoGravity = fillAspect ? .resizeAspectFill : .resizeAspect
    }
}

private final class PlayerContainerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
