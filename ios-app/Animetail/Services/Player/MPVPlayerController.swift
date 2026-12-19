import AVFoundation
import Foundation
import Observation
import QuartzCore
import SwiftUI
import UIKit

#if canImport(Libmpv)
import Libmpv
#endif

enum PlayerEngineType: String, CaseIterable, Identifiable {
    case mpv
    case avplayer

    var id: String { rawValue }
    var label: String {
        switch self {
        case .mpv: return "mpv (libmpv — Recommended)"
        case .avplayer: return "AVPlayer (System)"
        }
    }
}

enum MPVHardwareDecoding: String, CaseIterable, Identifiable {
    case autoSafe
    case videotoolbox
    case software

    var id: String { rawValue }
    var label: String {
        switch self {
        case .autoSafe: return "Auto (VideoToolbox)"
        case .videotoolbox: return "VideoToolbox (Strict)"
        case .software: return "Software (CPU)"
        }
    }
    var mpvValue: String {
        switch self {
        case .autoSafe: return "auto-safe"
        case .videotoolbox: return "videotoolbox"
        case .software: return "no"
        }
    }
}

enum MPVVideoProfile: String, CaseIterable, Identifiable {
    case fast
    case highQuality

    var id: String { rawValue }
    var label: String {
        switch self {
        case .fast: return "Fast (Battery Friendly)"
        case .highQuality: return "High Quality (gpu-hq)"
        }
    }
    var mpvValue: String {
        switch self {
        case .fast: return "fast"
        case .highQuality: return "high-quality"
        }
    }
}

struct MPVTrack: Identifiable, Hashable {
    let id: Int
    let title: String
    let language: String?
    let type: String // "audio" or "sub"
}

struct MPVConfiguration {
    var hwdec: MPVHardwareDecoding = .autoSafe
    var profile: MPVVideoProfile = .fast
    var deband: Bool = false
    var audioDelay: Double = 0
    var subtitleDelay: Double = 0
    var overrideAssStyles: Bool = false
    var subtitleFontSize: Double = 46
    var subtitleColorHex: String = "#FFFFFF"
    var subtitleBold: Bool = true
    var customMpvConf: String = ""
}

/// Native iOS `libmpv` controller backed by `MPVKit` (`Libmpv`) + MoltenVK/Metal.
/// Mirrors Android Aniyomi's `aniyomi-mpv-lib` (`MPVLib` + `BaseMPVView`) on iOS:
/// plays MKV/HEVC/AV1/HLS/MP4 with custom HTTP headers, VideoToolbox hwdec,
/// full `libass` styled subtitles, debanding, audio/sub delay, and custom `mpv.conf`.
@Observable
final class MPVPlayerController {
    var isPlaying: Bool = false
    var isBuffering: Bool = false
    var currentTime: Double = 0
    var duration: Double = 0
    var errorMessage: String?
    var audioTracks: [MPVTrack] = []
    var subtitleTracks: [MPVTrack] = []
    var selectedAudioTrackId: Int = 1
    var selectedSubtitleTrackId: Int = 0
    var onEndReached: (() -> Void)?

    static var isLibmpvLinked: Bool {
        #if canImport(Libmpv)
        return true
        #else
        return false
        #endif
    }

    #if canImport(Libmpv)
    private var mpv: OpaquePointer?
    private let eventQueue = DispatchQueue(label: "app.anitail.mpv.events", qos: .userInitiated)
    private var isRunningEventLoop = false
    private var pendingLoad: (url: URL, headers: [String: String], subtitleURL: URL?, config: MPVConfiguration, startPosition: Double?)?
    private var attachedLayer: CAMetalLayer?

    private enum PropID: UInt64 {
        case timePos = 1
        case duration = 2
        case pause = 3
        case pausedForCache = 4
        case trackList = 5
    }
    #endif

    deinit {
        shutdown()
    }

    func attachMetalLayer(_ layer: CAMetalLayer) {
        #if canImport(Libmpv)
        attachedLayer = layer
        if let pending = pendingLoad, mpv == nil {
            pendingLoad = nil
            startEngine(
                layer: layer,
                url: pending.url,
                headers: pending.headers,
                subtitleURL: pending.subtitleURL,
                config: pending.config,
                startPosition: pending.startPosition
            )
        }
        #endif
    }

    func load(
        url: URL,
        headers: [String: String],
        subtitleURL: URL?,
        config: MPVConfiguration,
        startPosition: Double?
    ) {
        #if canImport(Libmpv)
        if let layer = attachedLayer {
            if mpv == nil {
                startEngine(
                    layer: layer,
                    url: url,
                    headers: headers,
                    subtitleURL: subtitleURL,
                    config: config,
                    startPosition: startPosition
                )
            } else {
                applyHeaders(headers)
                applyConfig(config)
                if let startPosition, startPosition > 10 {
                    setOption("start", String(format: "%.2f", startPosition))
                } else {
                    setOption("start", "none")
                }
                sendCommand(["loadfile", url.absoluteString, "replace"])
                if let subtitleURL {
                    sendCommand(["sub-add", subtitleURL.absoluteString, "select"])
                }
            }
        } else {
            pendingLoad = (url, headers, subtitleURL, config, startPosition)
        }
        #else
        errorMessage = "Libmpv is not linked in this build."
        #endif
    }

    #if canImport(Libmpv)
    private func startEngine(
        layer: CAMetalLayer,
        url: URL,
        headers: [String: String],
        subtitleURL: URL?,
        config: MPVConfiguration,
        startPosition: Double?
    ) {
        guard let handle = mpv_create() else {
            Task { @MainActor in self.errorMessage = "Failed to initialize libmpv context." }
            return
        }
        mpv = handle

        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &wid)

        setOption("vo", "gpu-next")
        setOption("gpu-api", "vulkan")
        setOption("gpu-context", "moltenvk")
        setOption("keep-open", "no")
        setOption("demuxer-max-bytes", "64MiB")
        setOption("demuxer-max-back-bytes", "32MiB")
        setOption("cache", "yes")
        setOption("ytdl", "no")
        setOption("sub-auto", "fuzzy")

        applyHeaders(headers)
        applyConfig(config)

        if let startPosition, startPosition > 10 {
            setOption("start", String(format: "%.2f", startPosition))
        }

        let initStatus = mpv_initialize(handle)
        if initStatus < 0 {
            Task { @MainActor in self.errorMessage = "mpv_initialize failed (\(initStatus))." }
            shutdown()
            return
        }

        mpv_observe_property(handle, PropID.timePos.rawValue, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, PropID.duration.rawValue, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, PropID.pause.rawValue, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, PropID.pausedForCache.rawValue, "paused-for-cache", MPV_FORMAT_FLAG)

        startEventLoop()
        sendCommand(["loadfile", url.absoluteString, "replace"])
        if let subtitleURL {
            sendCommand(["sub-add", subtitleURL.absoluteString, "select"])
        }
    }

    private func applyHeaders(_ headers: [String: String]) {
        guard !headers.isEmpty else { return }
        var extra: [String] = []
        for (key, value) in headers {
            let lower = key.lowercased()
            if lower == "user-agent" {
                setOption("user-agent", value)
            } else if lower == "referer" || lower == "referrer" {
                setOption("referrer", value)
            } else {
                extra.append("\(key): \(value)")
            }
        }
        if !extra.isEmpty {
            setOption("http-header-fields", extra.joined(separator: ","))
        }
    }

    func applyConfig(_ config: MPVConfiguration) {
        setOption("hwdec", config.hwdec.mpvValue)
        setOption("profile", config.profile.mpvValue)
        setOption("deband", config.deband ? "yes" : "no")
        setOption("audio-delay", String(format: "%.3f", config.audioDelay))
        setOption("sub-delay", String(format: "%.3f", config.subtitleDelay))
        setOption("sub-ass-override", config.overrideAssStyles ? "force" : "no")
        setOption("sub-font-size", String(Int(config.subtitleFontSize)))
        setOption("sub-color", config.subtitleColorHex)
        setOption("sub-bold", config.subtitleBold ? "yes" : "no")

        // Apply custom user mpv.conf lines (just like Android Aniyomi)
        for rawLine in config.customMpvConf.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let eq = line.firstIndex(of: "=") {
                let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
                let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty { setOption(key, val) }
            } else {
                setOption(line, "yes")
            }
        }
    }

    private func startEventLoop() {
        guard !isRunningEventLoop else { return }
        isRunningEventLoop = true
        eventQueue.async { [weak self] in
            while let self, self.isRunningEventLoop, let handle = self.mpv {
                guard let eventPtr = mpv_wait_event(handle, 0.25) else { continue }
                let event = eventPtr.pointee
                if event.event_id == MPV_EVENT_NONE { continue }
                if event.event_id == MPV_EVENT_SHUTDOWN { break }

                switch event.event_id {
                case MPV_EVENT_FILE_LOADED:
                    self.refreshTrackList()
                    Task { @MainActor in self.isPlaying = true }

                case MPV_EVENT_END_FILE:
                    if let endPtr = event.data?.assumingMemoryBound(to: mpv_event_end_file.self),
                       endPtr.pointee.reason == MPV_END_FILE_REASON_EOF {
                        Task { @MainActor in self.onEndReached?() }
                    }

                case MPV_EVENT_PROPERTY_CHANGE:
                    guard let propPtr = event.data?.assumingMemoryBound(to: mpv_event_property.self) else { break }
                    let prop = propPtr.pointee
                    switch event.reply_userdata {
                    case PropID.timePos.rawValue:
                        if prop.format == MPV_FORMAT_DOUBLE, let val = prop.data?.assumingMemoryBound(to: Double.self).pointee {
                            Task { @MainActor in self.currentTime = val }
                        }
                    case PropID.duration.rawValue:
                        if prop.format == MPV_FORMAT_DOUBLE, let val = prop.data?.assumingMemoryBound(to: Double.self).pointee {
                            Task { @MainActor in self.duration = val }
                        }
                    case PropID.pause.rawValue:
                        if prop.format == MPV_FORMAT_FLAG, let val = prop.data?.assumingMemoryBound(to: Int32.self).pointee {
                            Task { @MainActor in self.isPlaying = (val == 0) }
                        }
                    case PropID.pausedForCache.rawValue:
                        if prop.format == MPV_FORMAT_FLAG, let val = prop.data?.assumingMemoryBound(to: Int32.self).pointee {
                            Task { @MainActor in self.isBuffering = (val != 0) }
                        }
                    default:
                        break
                    }

                default:
                    break
                }
            }
        }
    }

    private func refreshTrackList() {
        guard let handle = mpv else { return }
        var count: Int64 = 0
        guard mpv_get_property(handle, "track-list/count", MPV_FORMAT_INT64, &count) >= 0 else { return }

        var audios: [MPVTrack] = []
        var subs: [MPVTrack] = []
        var activeAudio = 1
        var activeSub = 0

        for i in 0..<Int(count) {
            let type = getStringProperty("track-list/\(i)/type") ?? ""
            var trackId: Int64 = 0
            mpv_get_property(handle, "track-list/\(i)/id", MPV_FORMAT_INT64, &trackId)
            let lang = getStringProperty("track-list/\(i)/lang")
            let title = getStringProperty("track-list/\(i)/title")
            var selected: Int32 = 0
            mpv_get_property(handle, "track-list/\(i)/selected", MPV_FORMAT_FLAG, &selected)

            let display = [title, lang?.uppercased()].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let label = display.isEmpty ? "Track \(trackId)" : display
            let track = MPVTrack(id: Int(trackId), title: label, language: lang, type: type)

            if type == "audio" {
                audios.append(track)
                if selected != 0 { activeAudio = Int(trackId) }
            } else if type == "sub" {
                subs.append(track)
                if selected != 0 { activeSub = Int(trackId) }
            }
        }

        Task { @MainActor in
            self.audioTracks = audios
            self.subtitleTracks = subs
            self.selectedAudioTrackId = activeAudio
            self.selectedSubtitleTrackId = activeSub
        }
    }

    private func getStringProperty(_ name: String) -> String? {
        guard let handle = mpv, let cStr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cStr) }
        return String(cString: cStr)
    }

    private func setOption(_ key: String, _ value: String) {
        guard let handle = mpv else { return }
        mpv_set_option_string(handle, key, value)
    }

    private func setProperty(_ key: String, _ value: String) {
        guard let handle = mpv else { return }
        mpv_set_property_string(handle, key, value)
    }

    private func sendCommand(_ args: [String]) {
        guard let handle = mpv else { return }
        var cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil { free(ptr) }
        }
        cArgs.withUnsafeMutableBufferPointer { buf in
            var constPtrs: [UnsafePointer<CChar>?] = buf.map { $0.map { UnsafePointer($0) } }
            _ = constPtrs.withUnsafeMutableBufferPointer { cBuf in
                mpv_command_async(handle, 0, cBuf.baseAddress)
            }
        }
    }
    #endif

    // MARK: - Playback Controls

    func play() {
        #if canImport(Libmpv)
        setProperty("pause", "no")
        isPlaying = true
        #endif
    }

    func pause() {
        #if canImport(Libmpv)
        setProperty("pause", "yes")
        isPlaying = false
        #endif
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: Double) {
        #if canImport(Libmpv)
        sendCommand(["seek", String(format: "%.2f", max(0, seconds)), "absolute"])
        currentTime = max(0, seconds)
        #endif
    }

    func seek(by seconds: Double) {
        #if canImport(Libmpv)
        sendCommand(["seek", String(format: "%.2f", seconds), "relative"])
        #endif
    }

    func setSpeed(_ rate: Float) {
        #if canImport(Libmpv)
        setProperty("speed", String(format: "%.2f", rate))
        #endif
    }

    func setVolume(_ normalized: Float) {
        #if canImport(Libmpv)
        setProperty("volume", String(Int(min(max(normalized, 0), 1) * 100)))
        #endif
    }

    func setAspectMode(_ mode: PlayerAspectMode) {
        #if canImport(Libmpv)
        switch mode {
        case .fit:
            setProperty("panscan", "0.0")
            setProperty("keepaspect", "yes")
        case .fill:
            setProperty("keepaspect", "yes")
            setProperty("panscan", "1.0")
        case .stretch:
            setProperty("panscan", "0.0")
            setProperty("keepaspect", "no")
        }
        #endif
    }

    func selectAudioTrack(_ id: Int) {
        #if canImport(Libmpv)
        setProperty("aid", "\(id)")
        selectedAudioTrackId = id
        #endif
    }

    func selectSubtitleTrack(_ id: Int?) {
        #if canImport(Libmpv)
        if let id {
            setProperty("sid", "\(id)")
            selectedSubtitleTrackId = id
        } else {
            setProperty("sid", "no")
            selectedSubtitleTrackId = 0
        }
        #endif
    }

    func setAudioDelay(_ seconds: Double) {
        #if canImport(Libmpv)
        setProperty("audio-delay", String(format: "%.3f", seconds))
        #endif
    }

    func setSubtitleDelay(_ seconds: Double) {
        #if canImport(Libmpv)
        setProperty("sub-delay", String(format: "%.3f", seconds))
        #endif
    }

    func toggleStatsOverlay() {
        #if canImport(Libmpv)
        sendCommand(["script-binding", "stats/display-stats-toggle"])
        #endif
    }

    func shutdown() {
        #if canImport(Libmpv)
        isRunningEventLoop = false
        if let handle = mpv {
            mpv = nil
            mpv_terminate_destroy(handle)
        }
        #endif
    }
}

/// SwiftUI view hosting a `CAMetalLayer` for `libmpv` MoltenVK rendering.
struct MPVMetalLayerView: UIViewRepresentable {
    let controller: MPVPlayerController

    func makeUIView(context: Context) -> MPVMetalContainerView {
        let view = MPVMetalContainerView()
        view.backgroundColor = .black
        view.metalLayer.framebufferOnly = true
        view.metalLayer.contentsScale = UIScreen.main.scale
        controller.attachMetalLayer(view.metalLayer)
        return view
    }

    func updateUIView(_ uiView: MPVMetalContainerView, context: Context) {
        uiView.metalLayer.contentsScale = UIScreen.main.scale
    }
}

final class MPVMetalContainerView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
}
