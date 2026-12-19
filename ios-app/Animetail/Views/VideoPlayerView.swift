import AVFoundation
import AVKit
import SwiftUI
import UIKit

enum PlayerAspectMode: String, CaseIterable, Identifiable {
    case fit
    case fill
    case stretch

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fit: return "Fit"
        case .fill: return "Crop / Fill"
        case .stretch: return "Stretch"
        }
    }

    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }

    var systemImage: String {
        switch self {
        case .fit: return "arrow.down.right.and.arrow.up.left"
        case .fill: return "arrow.up.left.and.arrow.down.right"
        case .stretch: return "rectangle.arrowtriangle.2.outward"
        }
    }

    func next() -> PlayerAspectMode {
        switch self {
        case .fit: return .fill
        case .fill: return .stretch
        case .stretch: return .fit
        }
    }
}

enum SubtitleTextColor: String, CaseIterable, Identifiable {
    case white
    case yellow
    case cyan
    case green

    var id: String { rawValue }

    var label: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .white: return .white
        case .yellow: return .yellow
        case .cyan: return .cyan
        case .green: return .green
        }
    }
}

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

/// Full-featured Android Aniyomi / Animetail mpv-style video player:
/// - Left/right vertical swipe for Brightness & Volume with live HUD bars
/// - Horizontal swipe fine-scrubbing with target timestamp & delta preview
/// - Configurable double-tap ±seek (5/10/15/30s) & long-press 2.0x speed boost
/// - Skip Intro (+85s configurable), Lock Screen, Speed picker (0.5x–2.0x),
///   Aspect modes (Fit / Crop / Stretch), Episode List drawer, Audio & Subtitle
///   track selector, full in-player Subtitle & Controls customization sheet.
struct VideoPlayerView: View {
    let initialSession: PlaybackSession

    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(TrackingStore.self) private var tracking
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(HistoryStore.self) private var history

    // Persisted Aniyomi/Animetail Player Preferences
    @AppStorage("playerDefaultSpeed") private var defaultSpeed: Double = 1.0
    @AppStorage("playerSkipSeconds") private var skipSeconds: Int = 85
    @AppStorage("playerDoubleTapSeconds") private var doubleTapSeconds: Int = 10
    @AppStorage("playerAutoNext") private var autoNext: Bool = true
    @AppStorage("playerShowSkipIntro") private var showSkipIntro: Bool = true
    @AppStorage("playerBrightnessVolumeGestures") private var brightnessVolumeGestures: Bool = true
    @AppStorage("playerHorizontalSeekGesture") private var horizontalSeekGesture: Bool = true
    @AppStorage("playerLongPressBoost") private var longPressBoost: Bool = true
    @AppStorage("playerAspectMode") private var aspectMode: PlayerAspectMode = .fit
    @AppStorage("playerShowRemainingTime") private var showRemainingTime: Bool = false
    @AppStorage("playerKeepScreenOn") private var keepScreenOn: Bool = true

    // Subtitle Customization Preferences
    @AppStorage("playerSubtitleSize") private var subtitleSize: Double = 18
    @AppStorage("playerSubtitleColor") private var subtitleColor: SubtitleTextColor = .white
    @AppStorage("playerSubtitleBold") private var subtitleBold: Bool = true
    @AppStorage("playerSubtitleShadow") private var subtitleShadow: Bool = true
    @AppStorage("playerSubtitleBgOpacity") private var subtitleBgOpacity: Double = 0.65
    @AppStorage("playerSubtitleBottomPadding") private var subtitleBottomPadding: Double = 28

    // Playback state
    @State private var currentEpisode: ExtensionEpisode
    @State private var currentSources: [StreamSource]
    @State private var selectedSourceIndex = 0
    @State private var player: AVPlayer?
    @State private var isPlaying = true
    @State private var playbackRate: Float = 1.0
    @State private var isSpeedBoosting = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing = false
    @State private var showHUD = true
    @State private var isLocked = false
    @State private var seekFeedback: String?
    @State private var isLoadingNext = false
    @State private var errorMessage: String?
    @State private var hasMarkedWatched = false
    @State private var timeObserverToken: Any?
    @State private var hideHUDTask: Task<Void, Never>?

    // Sheets
    @State private var showPlayerSettings = false
    @State private var showEpisodeDrawer = false

    // Gesture HUD state
    enum ActiveDragGesture {
        case none
        case brightness(startValue: Double)
        case volume(startValue: Float)
        case seek(startTime: Double)
    }
    @State private var activeDrag: ActiveDragGesture = .none
    @State private var gestureOverlayIcon: String?
    @State private var gestureOverlayTitle: String?
    @State private var gestureOverlayProgress: Double?

    // Softsub & embedded tracks
    @State private var subtitleCues: [SubtitleCue] = []
    @State private var activeSubtitleText: String?
    @State private var subtitlesEnabled = true
    @State private var audioTrackNames: [String] = []
    @State private var selectedAudioTrackIndex: Int?
    @State private var embeddedSubTrackNames: [String] = []
    @State private var selectedEmbeddedSubIndex: Int?

    private let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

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
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                if let player {
                    PlayerLayerView(player: player, gravity: aspectMode.gravity)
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

                // Gesture surface: double-tap ±seek, single-tap HUD, swipe brightness/volume/seek, long-press 2x
                gestureOverlay(size: geo.size)

                // Softsub overlay with full user styling
                if subtitlesEnabled, let activeSubtitleText, !activeSubtitleText.isEmpty {
                    VStack {
                        Spacer()
                        Text(activeSubtitleText)
                            .font(.system(size: subtitleSize, weight: subtitleBold ? .bold : .regular))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(subtitleColor.color)
                            .shadow(
                                color: subtitleShadow ? .black.opacity(0.9) : .clear,
                                radius: subtitleShadow ? 2 : 0,
                                x: 0,
                                y: 1
                            )
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Color.black.opacity(subtitleBgOpacity),
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .padding(.bottom, showHUD ? max(124, subtitleBottomPadding) : subtitleBottomPadding)
                            .padding(.horizontal, 24)
                    }
                    .allowsHitTesting(false)
                }

                // Long-press 2x speed boost banner
                if isSpeedBoosting {
                    VStack {
                        Label("2.0x Speed", systemImage: "forward.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(.black.opacity(0.75), in: Capsule())
                            .padding(.top, 20)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Brightness / Volume / Horizontal Seek live overlay
                if let title = gestureOverlayTitle, let icon = gestureOverlayIcon {
                    VStack(spacing: 8) {
                        Image(systemName: icon)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(title)
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                        if let progress = gestureOverlayProgress {
                            ProgressView(value: min(max(progress, 0), 1))
                                .tint(Theme.brand)
                                .frame(width: 120)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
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
                        .allowsHitTesting(false)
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
        }
        .statusBarHidden(!showHUD)
        .persistentSystemOverlays(showHUD ? .automatic : .hidden)
        .sheet(isPresented: $showPlayerSettings) {
            playerSettingsSheet
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showEpisodeDrawer) {
            episodeDrawerSheet
                .presentationDetents([.medium, .large])
        }
        .task {
            playbackRate = Float(defaultSpeed)
            UIApplication.shared.isIdleTimerDisabled = keepScreenOn
            configureAudioSession()
            await loadActiveSource()
            scheduleHUDHide()
        }
        .onChange(of: keepScreenOn) { _, newValue in
            UIApplication.shared.isIdleTimerDisabled = newValue
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            saveWatchProgress()
            tearDownPlayer()
        }
    }

    // MARK: - Gesture Layer

    @ViewBuilder
    private func gestureOverlay(size: CGSize) -> some View {
        if !isLocked {
            HStack(spacing: 0) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        seek(by: -Double(doubleTapSeconds), label: "-\(doubleTapSeconds)s")
                    }
                    .onTapGesture(count: 1) { toggleHUD() }

                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 1) { toggleHUD() }

                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        seek(by: Double(doubleTapSeconds), label: "+\(doubleTapSeconds)s")
                    }
                    .onTapGesture(count: 1) { toggleHUD() }
            }
            .ignoresSafeArea()
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.35)
                    .onEnded { _ in
                        guard longPressBoost, let player, isPlaying else { return }
                        isSpeedBoosting = true
                        player.rate = 2.0
                    }
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onEnded { _ in
                        if isSpeedBoosting {
                            isSpeedBoosting = false
                            if isPlaying { player?.rate = playbackRate }
                        }
                    }
            )
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onChanged { value in
                        handleDragChanged(value, in: size)
                    }
                    .onEnded { value in
                        handleDragEnded(value, in: size)
                    }
            )
        } else {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { toggleHUD() }
                .ignoresSafeArea()
        }
    }

    private func handleDragChanged(_ value: DragGesture.Value, in size: CGSize) {
        let dx = value.translation.width
        let dy = value.translation.height

        if case .none = activeDrag {
            if abs(dx) > abs(dy) {
                guard horizontalSeekGesture, duration > 0 else { return }
                activeDrag = .seek(startTime: currentTime)
            } else {
                guard brightnessVolumeGestures else { return }
                if value.startLocation.x < size.width * 0.5 {
                    activeDrag = .brightness(startValue: Double(UIScreen.main.brightness))
                } else {
                    activeDrag = .volume(startValue: player?.volume ?? 1.0)
                }
            }
        }

        switch activeDrag {
        case .brightness(let start):
            let delta = Double(-dy / max(size.height * 0.6, 180))
            let next = min(max(start + delta, 0.0), 1.0)
            UIScreen.main.brightness = CGFloat(next)
            gestureOverlayIcon = next < 0.35 ? "sun.min.fill" : "sun.max.fill"
            gestureOverlayTitle = "Brightness \(Int(next * 100))%"
            gestureOverlayProgress = next

        case .volume(let start):
            let delta = Float(-dy / max(size.height * 0.6, 180))
            let next = min(max(start + delta, 0.0), 1.0)
            player?.volume = next
            gestureOverlayIcon = next == 0 ? "speaker.slash.fill" : (next < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
            gestureOverlayTitle = "Volume \(Int(next * 100))%"
            gestureOverlayProgress = Double(next)

        case .seek(let startTime):
            let secondsDelta = Double(dx / max(size.width, 300)) * min(max(duration * 0.25, 60), 180)
            let target = min(max(startTime + secondsDelta, 0), duration)
            let sign = secondsDelta >= 0 ? "+" : "-"
            gestureOverlayIcon = secondsDelta >= 0 ? "goforward" : "gobackward"
            gestureOverlayTitle = "\(formatTime(target)) (\(sign)\(formatTime(abs(secondsDelta))))"
            gestureOverlayProgress = duration > 0 ? target / duration : nil

        case .none:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, in size: CGSize) {
        if case .seek(let startTime) = activeDrag, duration > 0 {
            let secondsDelta = Double(value.translation.width / max(size.width, 300)) * min(max(duration * 0.25, 60), 180)
            let target = min(max(startTime + secondsDelta, 0), duration)
            currentTime = target
            player?.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        }
        activeDrag = .none
        gestureOverlayIcon = nil
        gestureOverlayTitle = nil
        gestureOverlayProgress = nil
    }

    // MARK: - HUD (Android Aniyomi / Animetail mpv style)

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
            HStack(spacing: 10) {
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
                    Text("Ep \(currentEpisode.displayNumber)\(currentEpisode.title.map { " · \($0)" } ?? "") · \(initialSession.sourceName)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }

                Spacer()

                if initialSession.allEpisodes.count > 1 {
                    Button {
                        showEpisodeDrawer = true
                    } label: {
                        Image(systemName: "list.bullet.rectangle.portrait")
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .accessibilityLabel("Episodes")
                }

                // Quality / Server switcher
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
                        Label(activeSource?.quality ?? "Quality", systemImage: "tv")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.5), in: Capsule())
                    }
                }

                // Tracks (Audio & Subtitles)
                Menu {
                    Section("Subtitles") {
                        Button {
                            subtitlesEnabled.toggle()
                        } label: {
                            Label(
                                subtitlesEnabled ? "Hide External Subtitles" : "Show External Subtitles",
                                systemImage: subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble"
                            )
                        }

                        if !embeddedSubTrackNames.isEmpty {
                            Button {
                                selectEmbeddedSubtitle(index: nil)
                            } label: {
                                HStack {
                                    Text("Embedded: Off")
                                    if selectedEmbeddedSubIndex == nil { Image(systemName: "checkmark") }
                                }
                            }
                            ForEach(Array(embeddedSubTrackNames.enumerated()), id: \.offset) { idx, name in
                                Button {
                                    selectEmbeddedSubtitle(index: idx)
                                } label: {
                                    HStack {
                                        Text(name)
                                        if selectedEmbeddedSubIndex == idx { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                    }

                    if !audioTrackNames.isEmpty {
                        Section("Audio Track") {
                            ForEach(Array(audioTrackNames.enumerated()), id: \.offset) { idx, name in
                                Button {
                                    selectAudioTrack(index: idx)
                                } label: {
                                    HStack {
                                        Text(name)
                                        if selectedAudioTrackIndex == idx { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble")
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.45), in: Circle())
                }

                // Player Settings Gear
                Button {
                    showPlayerSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("Player Settings")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .background(
                LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
            )

            Spacer()

            // Center transport buttons
            HStack(spacing: 38) {
                Button {
                    Task { await switchEpisode(offset: -1) }
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.title2)
                        .foregroundStyle(hasPreviousEpisode ? .white : .white.opacity(0.35))
                }
                .disabled(!hasPreviousEpisode)

                Button {
                    seek(by: -Double(doubleTapSeconds), label: "-\(doubleTapSeconds)s")
                } label: {
                    Image(systemName: "gobackward")
                        .font(.title2)
                        .foregroundStyle(.white)
                }

                Button {
                    togglePlayPause()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(.black.opacity(0.5), in: Circle())
                }

                Button {
                    seek(by: Double(doubleTapSeconds), label: "+\(doubleTapSeconds)s")
                } label: {
                    Image(systemName: "goforward")
                        .font(.title2)
                        .foregroundStyle(.white)
                }

                Button {
                    Task { await switchEpisode(offset: 1) }
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.title2)
                        .foregroundStyle(hasNextEpisode ? .white : .white.opacity(0.35))
                }
                .disabled(!hasNextEpisode)
            }

            Spacer()

            // Bottom bar
            VStack(spacing: 10) {
                if showSkipIntro {
                    HStack {
                        Spacer()
                        Button {
                            seek(by: Double(skipSeconds), label: "+\(skipSeconds)s Skip")
                        } label: {
                            Label("Skip +\(skipSeconds)s", systemImage: "forward.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(Theme.brand.opacity(0.92), in: Capsule())
                        }
                    }
                }

                // Scrubber
                HStack(spacing: 10) {
                    Text(formatTime(currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 52, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { currentTime },
                            set: { newValue in
                                currentTime = newValue
                                player?.seek(to: CMTime(seconds: newValue, preferredTimescale: 600))
                            }
                        ),
                        in: 0...max(duration, 1),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing { scheduleHUDHide() }
                        }
                    )
                    .tint(Theme.brand)

                    Button {
                        showRemainingTime.toggle()
                    } label: {
                        Text(showRemainingTime ? "-\(formatTime(max(duration - currentTime, 0)))" : formatTime(duration))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 56, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                }

                // Bottom quick-action pills (Aniyomi / mpv style)
                HStack(spacing: 16) {
                    Button {
                        isLocked = true
                    } label: {
                        Label("Lock", systemImage: "lock.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }

                    Menu {
                        ForEach(rates, id: \.self) { rate in
                            Button {
                                playbackRate = rate
                                if isPlaying { player?.rate = rate }
                            } label: {
                                HStack {
                                    Text(String(format: "%.2gx", rate))
                                    if abs(playbackRate - rate) < 0.01 {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Label(String(format: "%.2gx", playbackRate), systemImage: "gauge.with.needle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }

                    Button {
                        aspectMode = aspectMode.next()
                        scheduleHUDHide()
                    } label: {
                        Label(aspectMode.label, systemImage: aspectMode.systemImage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }

                    Spacer()

                    if hasNextEpisode {
                        Button {
                            Task { await switchEpisode(offset: 1) }
                        } label: {
                            Label("Next Ep", systemImage: "forward.end.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.white.opacity(0.18), in: Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .padding(.top, 12)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
            )
        }
    }

    // MARK: - In-Player Settings Sheet (Aniyomi / Animetail style)

    private var playerSettingsSheet: some View {
        NavigationStack {
            Form {
                Section("Playback & Controls") {
                    Picker("Aspect Ratio", selection: $aspectMode) {
                        ForEach(PlayerAspectMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }

                    Picker("Double-Tap Seek", selection: $doubleTapSeconds) {
                        Text("5 seconds").tag(5)
                        Text("10 seconds").tag(10)
                        Text("15 seconds").tag(15)
                        Text("30 seconds").tag(30)
                    }

                    Stepper("Skip Intro: +\(skipSeconds)s", value: $skipSeconds, in: 15...180, step: 5)
                    Toggle("Show Skip Intro Button", isOn: $showSkipIntro)
                    Toggle("Auto-play Next Episode", isOn: $autoNext)
                    Toggle("Keep Screen On", isOn: $keepScreenOn)
                }

                Section("Gestures") {
                    Toggle("Brightness & Volume Swipe", isOn: $brightnessVolumeGestures)
                    Toggle("Horizontal Seek Swipe", isOn: $horizontalSeekGesture)
                    Toggle("Long-Press 2.0x Speed Boost", isOn: $longPressBoost)
                }

                Section("Subtitle Appearance") {
                    Toggle("Enable Subtitles", isOn: $subtitlesEnabled)

                    VStack(alignment: .leading) {
                        Text("Font Size: \(Int(subtitleSize)) pt")
                        Slider(value: $subtitleSize, in: 12...36, step: 1)
                            .tint(Theme.brand)
                    }

                    Picker("Text Color", selection: $subtitleColor) {
                        ForEach(SubtitleTextColor.allCases) { color in
                            Text(color.label).tag(color)
                        }
                    }

                    Toggle("Bold Text", isOn: $subtitleBold)
                    Toggle("Drop Shadow", isOn: $subtitleShadow)

                    VStack(alignment: .leading) {
                        Text("Background Opacity: \(Int(subtitleBgOpacity * 100))%")
                        Slider(value: $subtitleBgOpacity, in: 0...0.9, step: 0.05)
                            .tint(Theme.brand)
                    }

                    VStack(alignment: .leading) {
                        Text("Bottom Position: \(Int(subtitleBottomPadding)) pt")
                        Slider(value: $subtitleBottomPadding, in: 10...100, step: 4)
                            .tint(Theme.brand)
                    }
                }
            }
            .navigationTitle("Player Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showPlayerSettings = false }
                }
            }
        }
    }

    // MARK: - Episode List Drawer

    private var episodeDrawerSheet: some View {
        NavigationStack {
            List(initialSession.allEpisodes) { ep in
                Button {
                    showEpisodeDrawer = false
                    if let targetIdx = initialSession.allEpisodes.firstIndex(where: { $0.id == ep.id }),
                       let curIdx = currentEpisodeIndex,
                       targetIdx != curIdx {
                        Task { await switchEpisode(offset: targetIdx - curIdx) }
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Episode \(ep.displayNumber)")
                                .font(.subheadline.weight(.semibold))
                            if let title = ep.title, !title.isEmpty {
                                Text(title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if ep.id == currentEpisode.id {
                            Image(systemName: "waveform")
                                .foregroundStyle(Theme.brand)
                        }
                    }
                }
                .foregroundStyle(.primary)
            }
            .navigationTitle("Episodes (\(initialSession.allEpisodes.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showEpisodeDrawer = false }
                }
            }
        }
    }

    // MARK: - Player Lifecycle & Track Control

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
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

        // Load embedded audio & subtitle tracks asynchronously
        Task {
            await inspectMediaTracks(for: asset, item: item)
        }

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

    @MainActor
    private func inspectMediaTracks(for asset: AVURLAsset, item: AVPlayerItem) async {
        if let audioGroup = try? await asset.loadMediaSelectionGroup(for: .audible) {
            audioTrackNames = audioGroup.options.map { $0.displayName }
            let current = item.currentMediaSelection.selectedMediaOption(in: audioGroup)
            selectedAudioTrackIndex = current.flatMap { audioGroup.options.firstIndex(of: $0) }
        }
        if let legGroup = try? await asset.loadMediaSelectionGroup(for: .legible) {
            embeddedSubTrackNames = legGroup.options.map { $0.displayName }
            let current = item.currentMediaSelection.selectedMediaOption(in: legGroup)
            selectedEmbeddedSubIndex = current.flatMap { legGroup.options.firstIndex(of: $0) }
        }
    }

    private func selectAudioTrack(index: Int) {
        guard let item = player?.currentItem else { return }
        Task {
            if let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
               group.options.indices.contains(index) {
                await MainActor.run {
                    item.select(group.options[index], in: group)
                    selectedAudioTrackIndex = index
                }
            }
        }
    }

    private func selectEmbeddedSubtitle(index: Int?) {
        guard let item = player?.currentItem else { return }
        Task {
            if let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
                await MainActor.run {
                    if let index, group.options.indices.contains(index) {
                        item.select(group.options[index], in: group)
                        selectedEmbeddedSubIndex = index
                    } else {
                        item.select(nil, in: group)
                        selectedEmbeddedSubIndex = nil
                    }
                }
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
    let gravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        uiView.playerLayer.player = player
        uiView.playerLayer.videoGravity = gravity
    }
}

private final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
