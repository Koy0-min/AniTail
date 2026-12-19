import AVFoundation
import Foundation
import Observation

enum DownloadState: String, Codable {
    case queued
    case downloading
    case completed
    case failed
}

struct DownloadItem: Codable, Identifiable, Hashable {
    let id: String
    let animeId: Int
    let animeTitle: String
    let coverImageURL: URL?
    let episodeNumber: Double
    let episodeDisplayNumber: String
    let episodeHref: String
    let streamURL: URL
    let headers: [String: String]
    let isHLS: Bool
    var state: DownloadState
    var progress: Double
    var errorMessage: String?
    /// Relative path inside `Documents/Downloads/` (file for MP4, `.movpkg` bundle for HLS).
    var localRelativePath: String?
    var addedAt: Date

    var subtitleText: String {
        switch state {
        case .queued:
            return "Queued"
        case .downloading:
            return "Downloading · \(Int((progress * 100).rounded()))%"
        case .completed:
            return "Downloaded"
        case .failed:
            return errorMessage ?? "Download failed"
        }
    }
}

/// Aidoku-inspired persistent download manager supporting both direct MP4 files
/// (`URLSessionDownloadTask`) and HLS `.m3u8` streams (`AVAssetDownloadURLSession`).
@Observable
final class DownloadManager: NSObject {
    private(set) var items: [DownloadItem] = []

    private let metadataURL: URL
    private let downloadsDirectory: URL

    private var fileSession: URLSession!
    private var hlsSession: AVAssetDownloadURLSession!

    private var activeFileTasks: [String: URLSessionDownloadTask] = [:]
    private var activeHLSTasks: [String: AVAssetDownloadTask] = [:]
    private var taskToItemId: [Int: String] = [:]

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    override init() {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Animetail", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        metadataURL = appSupport.appendingPathComponent("downloads.json")

        let docs = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        downloadsDirectory = docs

        super.init()

        let fileConfig = URLSessionConfiguration.background(withIdentifier: "app.animetail.ios.downloads.file")
        fileConfig.isDiscretionary = false
        fileConfig.sessionSendsLaunchEvents = true
        fileSession = URLSession(configuration: fileConfig, delegate: self, delegateQueue: nil)

        let hlsConfig = URLSessionConfiguration.background(withIdentifier: "app.animetail.ios.downloads.hls")
        hlsSession = AVAssetDownloadURLSession(
            configuration: hlsConfig,
            assetDownloadDelegate: self,
            delegateQueue: .main
        )

        load()
    }

    // MARK: - Queries

    func itemId(animeId: Int, episodeHref: String) -> String {
        "\(animeId)-\(episodeHref)"
    }

    func item(for animeId: Int, episodeHref: String) -> DownloadItem? {
        let key = itemId(animeId: animeId, episodeHref: episodeHref)
        return items.first { $0.id == key }
    }

    /// Returns a playable local file URL if the episode is completely downloaded.
    func localURL(for item: DownloadItem) -> URL? {
        guard item.state == .completed, let rel = item.localRelativePath else { return nil }
        let url = downloadsDirectory.appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func localURL(animeId: Int, episodeHref: String) -> URL? {
        guard let item = item(for: animeId, episodeHref: episodeHref) else { return nil }
        return localURL(for: item)
    }

    // MARK: - Actions

    @MainActor
    func enqueue(anime: Anime, episode: ExtensionEpisode, source: StreamSource) {
        let id = itemId(animeId: anime.id, episodeHref: episode.href)
        if let existingIdx = items.firstIndex(where: { $0.id == id }) {
            if items[existingIdx].state == .completed || items[existingIdx].state == .downloading {
                return
            }
            items.remove(at: existingIdx)
        }

        let newItem = DownloadItem(
            id: id,
            animeId: anime.id,
            animeTitle: anime.title,
            coverImageURL: anime.coverImageURL,
            episodeNumber: episode.number,
            episodeDisplayNumber: episode.displayNumber,
            episodeHref: episode.href,
            streamURL: source.url,
            headers: source.headers,
            isHLS: source.isHLS,
            state: .queued,
            progress: 0,
            errorMessage: nil,
            localRelativePath: nil,
            addedAt: Date()
        )
        items.insert(newItem, at: 0)
        save()
        startDownload(for: id)
    }

    @MainActor
    func retry(_ id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].state = .queued
        items[idx].progress = 0
        items[idx].errorMessage = nil
        save()
        startDownload(for: id)
    }

    @MainActor
    func remove(_ id: String) {
        if let task = activeFileTasks.removeValue(forKey: id) {
            taskToItemId.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        if let task = activeHLSTasks.removeValue(forKey: id) {
            taskToItemId.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        if let item = items.first(where: { $0.id == id }), let rel = item.localRelativePath {
            let fileURL = downloadsDirectory.appendingPathComponent(rel)
            try? FileManager.default.removeItem(at: fileURL)
        }
        items.removeAll { $0.id == id }
        save()
    }

    @MainActor
    func clearCompleted() {
        let completedIds = items.filter { $0.state == .completed }.map(\.id)
        for id in completedIds {
            remove(id)
        }
    }

    // MARK: - Task execution

    @MainActor
    private func startDownload(for id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items[idx]
        items[idx].state = .downloading
        items[idx].errorMessage = nil
        save()

        if item.isHLS {
            var options: [String: Any] = [:]
            if !item.headers.isEmpty {
                options["AVURLAssetHTTPHeaderFieldsKey"] = item.headers
            }
            let asset = AVURLAsset(url: item.streamURL, options: options)
            let title = "\(item.animeTitle) Ep \(item.episodeDisplayNumber)"
            guard let task = hlsSession.makeAssetDownloadTask(
                asset: asset,
                assetTitle: title,
                assetArtworkData: nil,
                options: nil
            ) else {
                markFailed(id, message: "Could not start HLS download task.")
                return
            }
            activeHLSTasks[id] = task
            taskToItemId[task.taskIdentifier] = id
            task.resume()
        } else {
            var request = URLRequest(url: item.streamURL)
            for (k, v) in item.headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
            let task = fileSession.downloadTask(with: request)
            activeFileTasks[id] = task
            taskToItemId[task.taskIdentifier] = id
            task.resume()
        }
    }

    @MainActor
    private func updateProgress(_ id: String, progress: Double) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].state = .downloading
        items[idx].progress = min(max(progress, 0), 1)
    }

    @MainActor
    private func markCompleted(_ id: String, relativePath: String) {
        activeFileTasks.removeValue(forKey: id)
        activeHLSTasks.removeValue(forKey: id)
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].state = .completed
        items[idx].progress = 1.0
        items[idx].localRelativePath = relativePath
        items[idx].errorMessage = nil
        save()
    }

    @MainActor
    private func markFailed(_ id: String, message: String) {
        activeFileTasks.removeValue(forKey: id)
        activeHLSTasks.removeValue(forKey: id)
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].state = .failed
        items[idx].errorMessage = message
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: metadataURL),
              var decoded = try? decoder.decode([DownloadItem].self, from: data)
        else { return }
        // Any downloads interrupted by app termination become retryable failed items.
        for i in decoded.indices where decoded[i].state == .downloading || decoded[i].state == .queued {
            decoded[i].state = .failed
            decoded[i].errorMessage = "Interrupted — tap to retry"
        }
        items = decoded
    }

    private func save() {
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }
}

// MARK: - Direct File Download Delegate

extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0,
              let id = taskToItemId[downloadTask.taskIdentifier]
        else { return }
        let ratio = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            self.updateProgress(id, progress: ratio)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let id = taskToItemId.removeValue(forKey: downloadTask.taskIdentifier) else { return }
        let safeName = id.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let filename = "\(safeName).mp4"
        let destination = downloadsDirectory.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            Task { @MainActor in
                self.markCompleted(id, relativePath: filename)
            }
        } catch {
            Task { @MainActor in
                self.markFailed(id, message: error.localizedDescription)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        guard let id = taskToItemId.removeValue(forKey: task.taskIdentifier) else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor in
            self.markFailed(id, message: error.localizedDescription)
        }
    }
}

// MARK: - HLS Offline Download Delegate

extension DownloadManager: AVAssetDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        guard let id = taskToItemId[assetDownloadTask.taskIdentifier],
              timeRangeExpectedToLoad.duration.seconds > 0
        else { return }
        let loaded = loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        let ratio = loaded / timeRangeExpectedToLoad.duration.seconds
        Task { @MainActor in
            self.updateProgress(id, progress: ratio)
        }
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let id = taskToItemId.removeValue(forKey: assetDownloadTask.taskIdentifier) else { return }
        let safeName = id.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let bundleName = "\(safeName).movpkg"
        let destination = downloadsDirectory.appendingPathComponent(bundleName)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            Task { @MainActor in
                self.markCompleted(id, relativePath: bundleName)
            }
        } catch {
            // If moving out of the system HLS cache fails, keep the relative path if under Documents.
            Task { @MainActor in
                self.markFailed(id, message: error.localizedDescription)
            }
        }
    }
}
