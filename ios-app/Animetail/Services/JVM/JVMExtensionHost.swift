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
    let baseUrl: String?

    init(id: String, name: String, lang: String, supportsLatest: Bool, kind: JVMExtensionKind, baseUrl: String? = nil) {
        self.id = id
        self.name = name
        self.lang = lang
        self.supportsLatest = supportsLatest
        self.kind = kind
        self.baseUrl = baseUrl
    }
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

        anitail_jvm_set_cloudflare_solver { urlPtr, uaPtr in
            let url = urlPtr.map { String(cString: $0) } ?? ""
            let ua = uaPtr.map { String(cString: $0) } ?? ""
            let json = CloudflareSolver.shared.solveBlocking(urlString: url, userAgent: ua)
            return strdup(json)
        }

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
        let javaHomePath = javaHomeBundleURL?.path ?? Bundle.main.bundlePath
        AppLogger.shared.info("ensureStarted(): javaHome=\(javaHomePath)", category: "JVM")

        guard anitail_jvm_is_available_at(javaHomePath) else {
            AppLogger.shared.error("JVM runtime not bundled at \(javaHomePath)", category: "JVM")
            throw JVMHostError.runtimeNotBundled
        }
        guard let hostJar = hostJarBundleURL else {
            AppLogger.shared.error("anitail-extension-host.jar missing from bundle", category: "JVM")
            throw JVMHostError.hostJarMissing
        }
        let dataDirPath = baseDir.path

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                var errBuf = [CChar](repeating: 0, count: 1024)
                let rc = anitail_jvm_start(javaHomePath, hostJar.path, dataDirPath, &errBuf, Int32(errBuf.count))
                if rc == 0 {
                    cont.resume()
                } else {
                    let msg = String(cString: errBuf)
                    AppLogger.shared.error("anitail_jvm_start failed (rc=\(rc)): \(msg)", category: "JVM")
                    cont.resume(throwing: JVMHostError.startFailed(msg))
                }
            }
        }

        isStarted = true
        statusMessage = "OpenJDK Zero running (-Xint)"
        AppLogger.shared.info("Embedded JVM started successfully", category: "JVM")

        // Sync saved Default User-Agent string into NetworkHelper
        _ = try? await dispatch(op: "setUserAgent", params: [
            "userAgent": CloudflareSolver.currentUserAgent,
        ])

        // Reload previously installed `.jar` plugins into the JVM and refresh discovered sources
        struct ReloadResp: Decodable {
            let ok: Bool
            let kind: JVMExtensionKind?
            let sources: [JVMSourceDescriptor]?
        }
        var metadataChanged = false
        for idx in installedExtensions.indices {
            let ext = installedExtensions[idx]
            let jarPath = jarsDir.appendingPathComponent(ext.jarFileName).path
            guard FileManager.default.fileExists(atPath: jarPath) else { continue }
            AppLogger.shared.debug("Reloading installed JAR: \(ext.pkgName)", category: "JVM")
            if let raw = try? await dispatch(op: "loadJar", params: [
                "jarPath": jarPath,
                "pkgName": ext.pkgName,
            ]),
               let parsed = try? JSONDecoder().decode(ReloadResp.self, from: raw),
               parsed.ok,
               let refreshed = parsed.sources,
               !refreshed.isEmpty,
               refreshed != ext.sources
            {
                installedExtensions[idx] = InstalledJVMExtension(
                    pkgName: ext.pkgName,
                    name: ext.name,
                    version: ext.version,
                    language: ext.language,
                    iconURL: ext.iconURL,
                    kind: parsed.kind ?? ext.kind,
                    jarFileName: ext.jarFileName,
                    sources: refreshed,
                    installedAt: ext.installedAt
                )
                metadataChanged = true
                AppLogger.shared.info("Refreshed \(refreshed.count) source(s) for \(ext.pkgName)", category: "JVM")
            }
        }
        if metadataChanged {
            saveMetadata()
        }
    }

    // MARK: - Boot Self-Test (Steps a -> d)

    /// Step (a): Start the VM on the dedicated 24 MB stack thread and read `System.getProperty("java.version")`.
    @MainActor
    func selfTestStepA_StartAndJavaVersion() async throws -> String {
        try await ensureStarted()
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                var outBuf = [CChar](repeating: 0, count: 256)
                var errBuf = [CChar](repeating: 0, count: 1024)
                let rc = anitail_jvm_get_java_version(&outBuf, Int32(outBuf.count), &errBuf, Int32(errBuf.count))
                if rc == 0 {
                    let ver = String(cString: outBuf)
                    AppLogger.shared.info("Self-test (a) PASS: java.version=\(ver)", category: "JVM")
                    cont.resume(returning: ver)
                } else {
                    let msg = String(cString: errBuf)
                    AppLogger.shared.error("Self-test (a) FAIL: \(msg)", category: "JVM")
                    cont.resume(throwing: JVMHostError.hostError(msg.isEmpty ? "Failed to read java.version (rc=\(rc))" : msg))
                }
            }
        }
    }

    /// Step (b): Load `AniTailExtensionHost` from `anitail-extension-host.jar` and call `selfTestPing()` -> `"ok"`.
    @MainActor
    func selfTestStepB_HostClassPing() async throws -> String {
        try await ensureStarted()
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                var outBuf = [CChar](repeating: 0, count: 256)
                var errBuf = [CChar](repeating: 0, count: 1024)
                let rc = anitail_jvm_selftest_host_ping(&outBuf, Int32(outBuf.count), &errBuf, Int32(errBuf.count))
                if rc == 0 {
                    let val = String(cString: outBuf)
                    AppLogger.shared.info("Self-test (b) PASS: selfTestPing()=\(val)", category: "JVM")
                    cont.resume(returning: val)
                } else {
                    let msg = String(cString: errBuf)
                    AppLogger.shared.error("Self-test (b) FAIL: \(msg)", category: "JVM")
                    cont.resume(throwing: JVMHostError.hostError(msg.isEmpty ? "selfTestPing failed (rc=\(rc))" : msg))
                }
            }
        }
    }

    /// Step (c): Download one small extension APK and convert it to a JAR without loading classes.
    @MainActor
    func selfTestStepC_ConvertSmallApk(entry: RepoExtensionEntry) async throws -> (jarPath: String, pkgName: String, apkBytes: Int, jarBytes: Int) {
        try await ensureStarted()
        guard let pkgName = entry.pkgName, !pkgName.isEmpty,
              let apkName = entry.apkName, !apkName.isEmpty,
              let repoURL = URL(string: entry.repoURL)
        else {
            throw JVMHostError.invalidAPKURL
        }

        let apkURL = repoURL.deletingLastPathComponent()
            .appendingPathComponent("apk")
            .appendingPathComponent(apkName)

        AppLogger.shared.info("Self-test (c): downloading \(apkName) from \(apkURL.absoluteString)", category: "JVM")
        var req = URLRequest(url: apkURL)
        req.timeoutInterval = 60
        req.setValue("AniTail-iOS/0.5", forHTTPHeaderField: "User-Agent")
        let (apkData, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw JVMHostError.downloadFailed(http.statusCode)
        }

        let tempAPK = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-\(pkgName)-\(UUID().uuidString).apk")
        try apkData.write(to: tempAPK, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempAPK) }

        let destJar = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-\(pkgName).jar")
        try? FileManager.default.removeItem(at: destJar)

        AppLogger.shared.info("Self-test (c): converting \(apkData.count) byte APK to JAR...", category: "JVM")
        let raw = try await dispatch(op: "convertApkOnly", params: [
            "apkPath": tempAPK.path,
            "jarPath": destJar.path,
        ])

        struct ConvertResp: Decodable {
            let ok: Bool
            let error: String?
            let jarPath: String?
            let jarBytes: Int?
        }

        let parsed = try JSONDecoder().decode(ConvertResp.self, from: raw)
        guard parsed.ok else {
            let err = parsed.error ?? "convertApkOnly failed."
            AppLogger.shared.error("Self-test (c) FAIL: \(err)", category: "JVM")
            throw JVMHostError.hostError(err)
        }

        let outPath = parsed.jarPath ?? destJar.path
        let outBytes = parsed.jarBytes ?? 0
        AppLogger.shared.info("Self-test (c) PASS: JAR written (\(outBytes) bytes)", category: "JVM")
        return (outPath, pkgName, apkData.count, outBytes)
    }

    /// Step (d): Load the converted JAR and list its discovered sources.
    @MainActor
    func selfTestStepD_LoadJarAndListSources(jarPath: String, pkgName: String) async throws -> [JVMSourceDescriptor] {
        try await ensureStarted()
        AppLogger.shared.info("Self-test (d): loading JAR \(jarPath)...", category: "JVM")
        let raw = try await dispatch(op: "loadJar", params: [
            "jarPath": jarPath,
            "pkgName": pkgName,
        ])

        struct LoadResp: Decodable {
            let ok: Bool
            let error: String?
            let sources: [JVMSourceDescriptor]?
        }

        let parsed = try JSONDecoder().decode(LoadResp.self, from: raw)
        guard parsed.ok else {
            let err = parsed.error ?? "loadJar failed."
            AppLogger.shared.error("Self-test (d) FAIL: \(err)", category: "JVM")
            throw JVMHostError.hostError(err)
        }
        let sources = parsed.sources ?? []
        AppLogger.shared.info("Self-test (d) PASS: \(sources.count) source(s) discovered", category: "JVM")
        return sources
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

    // MARK: - Networking / User-Agent / Cookies / WebView

    func setUserAgent(_ userAgent: String) async {
        let trimmed = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? CloudflareSolver.defaultUserAgent : trimmed
        UserDefaults.standard.set(effective, forKey: CloudflareSolver.userAgentDefaultsKey)
        guard isStarted else { return }
        _ = try? await dispatch(op: "setUserAgent", params: ["userAgent": effective])
    }

    func clearCookies() async {
        await CloudflareSolver.clearAllWebViewCookies()
        guard isStarted else { return }
        _ = try? await dispatch(op: "clearCookies", params: [:])
    }

    func syncCookies(url: URL, cookies: [[String: Any]]) async {
        guard !cookies.isEmpty else { return }
        try? await ensureStarted()
        _ = try? await dispatch(op: "setCookies", params: [
            "url": url.absoluteString,
            "cookies": cookies,
        ])
    }

    func getSourceBaseUrl(sourceId: String) async -> String? {
        try? await ensureStarted()
        guard let raw = try? await dispatch(op: "getSourceBaseUrl", params: ["sourceId": sourceId]) else {
            return nil
        }
        struct Resp: Decodable {
            let ok: Bool
            let baseUrl: String?
        }
        guard let resp = try? JSONDecoder().decode(Resp.self, from: raw),
              resp.ok,
              let url = resp.baseUrl,
              !url.isEmpty
        else { return nil }
        return url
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
