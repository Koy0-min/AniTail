import Foundation
import Observation

enum JVMExtensionKind: String, Codable, Hashable {
    case manga
    case anime

    var label: String {
        switch self {
        case .manga: return "Manga · On-Device JAR"
        case .anime: return "Anime · On-Device JAR"
        }
    }
}

struct JVMSourceDescriptor: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let lang: String
    let supportsLatest: Bool
    let kind: JVMExtensionKind
}

struct InstalledJVMExtension: Codable, Identifiable, Hashable {
    var id: String { pkgName }
    let pkgName: String
    let name: String
    let version: String
    let language: String
    let iconURL: String?
    let kind: JVMExtensionKind
    let jarFileName: String
    let sources: [JVMSourceDescriptor]
    let installedAt: Date
}

struct JVMMediaItem: Identifiable, Hashable, Decodable {
    var id: String { url }
    let url: String
    let title: String
    let thumbnailUrl: String?
    let author: String?
    let description: String?
    let genre: String?
}

struct JVMChapterItem: Identifiable, Hashable, Decodable {
    var id: String { url }
    let url: String
    let name: String
    let chapterNumber: Double
    let dateUpload: Int64
    let scanlator: String?
}

struct JVMEpisodeItem: Identifiable, Hashable, Decodable {
    var id: String { url }
    let url: String
    let name: String
    let episodeNumber: Double
    let dateUpload: Int64
    let scanlator: String?
}

enum JVMHostError: LocalizedError {
    case runtimeNotBundled
    case hostJarMissing
    case startFailed(String)
    case invalidAPKURL
    case downloadFailed(Int)
    case hostError(String)
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case .runtimeNotBundled:
            return "Embedded OpenJDK iOS runtime is not bundled in this build yet. Run the Build OpenJDK iOS Runtime workflow to enable on-device .apk → .jar extensions."
        case .hostJarMissing:
            return "anitail-extension-host.jar is missing from the app bundle."
        case .startFailed(let msg):
            return "Failed to start embedded JVM: \(msg)"
        case .invalidAPKURL:
            return "Could not construct APK download URL for this extension."
        case .downloadFailed(let code):
            return "APK download failed (HTTP \(code))."
        case .hostError(let msg):
            return msg
        case .decodingFailed:
            return "Could not decode response from JVM extension host."
        }
    }
}

/// On-device JVM extension host (OpenJDK Mobile Zero in `-Xint` interpreter mode).
/// Converts Tachiyomi (manga) and Aniyomi (anime) `.apk` extensions into `.jar`
/// plugins on-device and routes `eu.kanade.tachiyomi.extension.*` vs
/// `eu.kanade.tachiyomi.animeextension.*` to the right host API.
@Observable
final class JVMExtensionHost {
    private(set) var isRuntimeAvailable: Bool = false
    private(set) var isStarted: Bool = false
    private(set) var statusMessage: String = "Checking embedded JVM…"
    private(set) var installedExtensions: [InstalledJVMExtension] = []

    private let baseDir: URL
    private let jarsDir: URL
    private let metadataURL: URL
    private let queue = DispatchQueue(label: "app.anitail.jvm.host", qos: .userInitiated)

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

    init() {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Animetail", isDirectory: true)
        baseDir = support.appendingPathComponent("jvm_host", isDirectory: true)
        jarsDir = support.appendingPathComponent("jvm_jars", isDirectory: true)
        metadataURL = support.appendingPathComponent("jvm_extensions.json")
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: jarsDir, withIntermediateDirectories: true)

        let jvmPresent = anitail_jvm_is_available_at(javaHomeBundleURL?.path ?? "")
        isRuntimeAvailable = jvmPresent && hostJarBundleURL != nil
        if isRuntimeAvailable {
            statusMessage = "OpenJDK 17 iOS (-Xint) ready"
        } else if !jvmPresent {
            statusMessage = "OpenJDK runtime not bundled in this build"
        } else {
            statusMessage = "Host JAR not bundled"
        }
        loadMetadata()
    }

    var allMangaSources: [JVMSourceDescriptor] {
        installedExtensions.flatMap { $0.sources.filter { $0.kind == .manga } }
    }

    var allAnimeSources: [JVMSourceDescriptor] {
        installedExtensions.flatMap { $0.sources.filter { $0.kind == .anime } }
    }

    private var hostJarBundleURL: URL? {
        Bundle.main.url(forResource: "anitail-extension-host", withExtension: "jar")
    }

    private var javaHomeBundleURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("java_bundle", isDirectory: true)
    }

    static func classifyPackage(_ pkgName: String) -> JVMExtensionKind {
        if pkgName.hasPrefix("eu.kanade.tachiyomi.animeextension.") {
            return .anime
        }
        return .manga
    }

    // MARK: - Lifecycle

    @MainActor
    func ensureStarted() async throws {
        if isStarted { return }
        guard anitail_jvm_is_available_at(javaHomeBundleURL?.path ?? "") else {
            throw JVMHostError.runtimeNotBundled
        }
        guard let hostJar = hostJarBundleURL else {
            throw JVMHostError.hostJarMissing
        }
        let javaHomePath = javaHomeBundleURL?.path ?? Bundle.main.bundlePath
        let dataDirPath = baseDir.path

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                var errBuf = [CChar](repeating: 0, count: 512)
                let rc = anitail_jvm_start(javaHomePath, hostJar.path, dataDirPath, &errBuf, Int32(errBuf.count))
                if rc == 0 {
                    cont.resume()
                } else {
                    let msg = String(cString: errBuf)
                    cont.resume(throwing: JVMHostError.startFailed(msg))
                }
            }
        }

        isStarted = true
        statusMessage = "OpenJDK Zero running (-Xint)"

        // Reload previously installed `.jar` plugins into the JVM
        for ext in installedExtensions {
            let jarPath = jarsDir.appendingPathComponent(ext.jarFileName).path
            if FileManager.default.fileExists(atPath: jarPath) {
                _ = try? await dispatch(op: "loadJar", params: [
                    "jarPath": jarPath,
                    "pkgName": ext.pkgName,
                ])
            }
        }
    }

    // MARK: - Install `.apk` -> `.jar`

    @MainActor
    func installFromRepoEntry(_ entry: RepoExtensionEntry) async throws -> InstalledJVMExtension {
        try await ensureStarted()

        guard let pkgName = entry.pkgName, !pkgName.isEmpty,
              let apkName = entry.apkName, !apkName.isEmpty,
              let repoURL = URL(string: entry.repoURL)
        else {
            throw JVMHostError.invalidAPKURL
        }

        let repoBase = repoURL.deletingLastPathComponent()
        let apkURL = repoBase.appendingPathComponent("apk").appendingPathComponent(apkName)

        var req = URLRequest(url: apkURL)
        req.timeoutInterval = 60
        req.setValue("AniTail-iOS/0.5", forHTTPHeaderField: "User-Agent")
        let (apkData, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw JVMHostError.downloadFailed(http.statusCode)
        }

        let tempAPK = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(pkgName)-\(UUID().uuidString).apk")
        try apkData.write(to: tempAPK, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempAPK) }

        let jarFileName = "\(pkgName).jar"
        let destJar = jarsDir.appendingPathComponent(jarFileName)

        let raw = try await dispatch(op: "installApk", params: [
            "apkPath": tempAPK.path,
            "jarPath": destJar.path,
            "pkgName": pkgName,
        ])

        struct InstallResp: Decodable {
            let ok: Bool
            let error: String?
            let kind: JVMExtensionKind?
            let sources: [JVMSourceDescriptor]?
        }

        let parsed = try JSONDecoder().decode(InstallResp.self, from: raw)
        guard parsed.ok else {
            throw JVMHostError.hostError(parsed.error ?? "APK to JAR conversion failed.")
        }

        let kind = parsed.kind ?? Self.classifyPackage(pkgName)
        let installed = InstalledJVMExtension(
            pkgName: pkgName,
            name: entry.name,
            version: entry.version,
            language: entry.language,
            iconURL: entry.iconURL?.absoluteString,
            kind: kind,
            jarFileName: jarFileName,
            sources: parsed.sources ?? [],
            installedAt: Date()
        )

        if let idx = installedExtensions.firstIndex(where: { $0.id == installed.id }) {
            installedExtensions[idx] = installed
        } else {
            installedExtensions.append(installed)
        }
        saveMetadata()
        return installed
    }

    @MainActor
    func removeExtension(_ pkgName: String) {
        if let ext = installedExtensions.first(where: { $0.pkgName == pkgName }) {
            let jarURL = jarsDir.appendingPathComponent(ext.jarFileName)
            try? FileManager.default.removeItem(at: jarURL)
        }
        installedExtensions.removeAll { $0.pkgName == pkgName }
        saveMetadata()
    }

    // MARK: - Manga Host API

    func getPopularManga(sourceId: String, page: Int = 1) async throws -> [JVMMediaItem] {
        try await fetchMediaList(op: "getPopularManga", params: ["sourceId": sourceId, "page": page])
    }

    func getLatestManga(sourceId: String, page: Int = 1) async throws -> [JVMMediaItem] {
        try await fetchMediaList(op: "getLatestManga", params: ["sourceId": sourceId, "page": page])
    }

    func getSearchManga(sourceId: String, query: String, page: Int = 1) async throws -> [JVMMediaItem] {
        try await fetchMediaList(op: "getSearchManga", params: ["sourceId": sourceId, "query": query, "page": page])
    }

    func getChapterList(sourceId: String, manga: JVMMediaItem) async throws -> [JVMChapterItem] {
        try await ensureStarted()
        let raw = try await dispatch(op: "getChapterList", params: [
            "sourceId": sourceId,
            "url": manga.url,
            "title": manga.title,
        ])
        struct Resp: Decodable {
            let ok: Bool
            let error: String?
            let chapters: [JVMChapterItem]?
        }
        let resp = try JSONDecoder().decode(Resp.self, from: raw)
        guard resp.ok else { throw JVMHostError.hostError(resp.error ?? "Failed to load chapters.") }
        return resp.chapters ?? []
    }

    func getPageList(sourceId: String, chapter: JVMChapterItem) async throws -> [MangaPage] {
        try await ensureStarted()
        let raw = try await dispatch(op: "getPageList", params: [
            "sourceId": sourceId,
            "chapterUrl": chapter.url,
            "chapterName": chapter.name,
        ])
        struct PageDTO: Decodable {
            let index: Int
            let url: String
        }
        struct Resp: Decodable {
            let ok: Bool
            let error: String?
            let headers: [String: String]?
            let pages: [PageDTO]?
        }
        let resp = try JSONDecoder().decode(Resp.self, from: raw)
        guard resp.ok else { throw JVMHostError.hostError(resp.error ?? "Failed to load pages.") }
        let hdrs = resp.headers ?? [:]
        return (resp.pages ?? []).compactMap { p in
            guard let u = URL(string: p.url) else { return nil }
            return MangaPage(index: p.index, url: u, headers: hdrs)
        }
    }

    // MARK: - Anime Host API

    func getPopularAnime(sourceId: String, page: Int = 1) async throws -> [JVMMediaItem] {
        try await fetchMediaList(op: "getPopularAnime", params: ["sourceId": sourceId, "page": page])
    }

    func getLatestAnime(sourceId: String, page: Int = 1) async throws -> [JVMMediaItem] {
        try await fetchMediaList(op: "getLatestAnime", params: ["sourceId": sourceId, "page": page])
    }

    func getSearchAnime(sourceId: String, query: String, page: Int = 1) async throws -> [JVMMediaItem] {
        try await fetchMediaList(op: "getSearchAnime", params: ["sourceId": sourceId, "query": query, "page": page])
    }

    func getEpisodeList(sourceId: String, anime: JVMMediaItem) async throws -> [JVMEpisodeItem] {
        try await ensureStarted()
        let raw = try await dispatch(op: "getEpisodeList", params: [
            "sourceId": sourceId,
            "url": anime.url,
            "title": anime.title,
        ])
        struct Resp: Decodable {
            let ok: Bool
            let error: String?
            let episodes: [JVMEpisodeItem]?
        }
        let resp = try JSONDecoder().decode(Resp.self, from: raw)
        guard resp.ok else { throw JVMHostError.hostError(resp.error ?? "Failed to load episodes.") }
        return resp.episodes ?? []
    }

    func getVideoList(sourceId: String, episode: JVMEpisodeItem) async throws -> [StreamSource] {
        try await ensureStarted()
        let raw = try await dispatch(op: "getVideoList", params: [
            "sourceId": sourceId,
            "episodeUrl": episode.url,
            "episodeName": episode.name,
        ])
        struct SubDTO: Decodable {
            let url: String
            let lang: String?
        }
        struct VideoDTO: Decodable {
            let url: String
            let quality: String?
            let headers: [String: String]?
            let subtitles: [SubDTO]?
        }
        struct Resp: Decodable {
            let ok: Bool
            let error: String?
            let videos: [VideoDTO]?
        }
        let resp = try JSONDecoder().decode(Resp.self, from: raw)
        guard resp.ok else { throw JVMHostError.hostError(resp.error ?? "Failed to resolve video streams.") }
        return (resp.videos ?? []).compactMap { v in
            guard let videoURL = URL(string: v.url) else { return nil }
            let subURL = v.subtitles?.first.flatMap { URL(string: $0.url) }
            return StreamSource(
                url: videoURL,
                headers: v.headers ?? [:],
                subtitleURL: subURL,
                quality: v.quality
            )
        }
    }

    // MARK: - Internal JNI Dispatch

    private func fetchMediaList(op: String, params: [String: Any]) async throws -> [JVMMediaItem] {
        try await ensureStarted()
        let raw = try await dispatch(op: op, params: params)
        struct Resp: Decodable {
            let ok: Bool
            let error: String?
            let items: [JVMMediaItem]?
        }
        let resp = try JSONDecoder().decode(Resp.self, from: raw)
        guard resp.ok else { throw JVMHostError.hostError(resp.error ?? "Source request failed.") }
        return resp.items ?? []
    }

    private func dispatch(op: String, params: [String: Any]) async throws -> Data {
        var payload = params
        payload["op"] = op
        payload["dataDir"] = baseDir.path
        let reqData = try JSONSerialization.data(withJSONObject: payload)
        guard let reqString = String(data: reqData, encoding: .utf8) else {
            throw JVMHostError.decodingFailed
        }

        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                guard let rawPtr = anitail_jvm_dispatch(reqString) else {
                    cont.resume(throwing: JVMHostError.decodingFailed)
                    return
                }
                defer { anitail_jvm_free_string(rawPtr) }
                let str = String(cString: rawPtr)
                guard let data = str.data(using: .utf8) else {
                    cont.resume(throwing: JVMHostError.decodingFailed)
                    return
                }
                cont.resume(returning: data)
            }
        }
    }

    // MARK: - Persistence

    private func loadMetadata() {
        guard let data = try? Data(contentsOf: metadataURL),
              let decoded = try? decoder.decode([InstalledJVMExtension].self, from: data)
        else { return }
        installedExtensions = decoded
    }

    private func saveMetadata() {
        guard let data = try? encoder.encode(installedExtensions) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }
}
