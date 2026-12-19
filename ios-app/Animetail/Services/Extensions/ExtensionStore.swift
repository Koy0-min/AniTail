import Foundation
import Observation

enum ExtensionStoreError: LocalizedError {
    case invalidURL
    case httpError(Int)
    case emptyScript

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid HTTPS URL to a Sora-compatible module JSON file."
        case .httpError(let code):
            return "Failed to download module (HTTP \(code))."
        case .emptyScript:
            return "The module's JavaScript file was empty."
        }
    }
}

/// Manages installed third-party Sora-compatible JS extension modules.
@Observable
final class ExtensionStore {
    private(set) var modules: [ExtensionModule] = []
    var activeModuleId: String? {
        didSet {
            UserDefaults.standard.set(activeModuleId, forKey: Self.activeModuleKey)
        }
    }

    private static let activeModuleKey = "Extensions.activeModuleId"
    private let runtime = JSExtensionRuntime()
    private let fileURL: URL

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(fileName: String = "extensions.json") {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Animetail", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(fileName)
        activeModuleId = UserDefaults.standard.string(forKey: Self.activeModuleKey)
        load()
        if activeModuleId == nil || !modules.contains(where: { $0.id == activeModuleId }) {
            activeModuleId = modules.first?.id
        }
    }

    var activeModule: ExtensionModule? {
        if let activeModuleId, let match = modules.first(where: { $0.id == activeModuleId }) {
            return match
        }
        return modules.first
    }

    // MARK: - Module management

    /// Installs or updates a Sora-compatible module from its manifest JSON URL.
    @MainActor
    func install(manifestURLString: String) async throws -> ExtensionModule {
        let trimmed = manifestURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let manifestURL = URL(string: trimmed),
              manifestURL.scheme == "https" || manifestURL.scheme == "http"
        else {
            throw ExtensionStoreError.invalidURL
        }

        let manifestData = try await fetchData(from: manifestURL)
        let dto = try JSONDecoder().decode(ExtensionManifestDTO.self, from: manifestData)

        guard let scriptURL = URL(string: dto.scriptUrl) else {
            throw ExtensionStoreError.invalidURL
        }
        let scriptData = try await fetchData(from: scriptURL)
        guard let scriptSource = String(data: scriptData, encoding: .utf8),
              !scriptSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw ExtensionStoreError.emptyScript
        }

        let module = ExtensionModule(
            manifestURL: trimmed,
            sourceName: dto.sourceName,
            iconUrl: dto.iconUrl,
            authorName: dto.author?.name,
            version: dto.version,
            language: dto.language,
            streamType: dto.streamType,
            qualityType: dto.qualityType,
            baseUrl: dto.baseUrl,
            searchBaseUrl: dto.searchBaseUrl,
            scriptUrl: dto.scriptUrl,
            type: dto.type,
            asyncJS: dto.asyncJS ?? true,
            softsub: dto.softsub ?? false,
            scriptSource: scriptSource,
            installedAt: Date()
        )

        if let index = modules.firstIndex(where: { $0.id == module.id }) {
            modules[index] = module
        } else {
            modules.append(module)
        }
        if activeModuleId == nil {
            activeModuleId = module.id
        }
        save()
        return module
    }

    @MainActor
    func installFromRepoEntry(_ entry: RepoExtensionEntry) async throws -> ExtensionModule {
        if let manifestURL = entry.manifestURL, !manifestURL.isEmpty {
            return try await install(manifestURLString: manifestURL)
        }
        guard let scriptURLString = entry.scriptURL,
              let scriptURL = URL(string: scriptURLString)
        else {
            throw ExtensionStoreError.invalidURL
        }
        let scriptData = try await fetchData(from: scriptURL)
        guard let scriptSource = String(data: scriptData, encoding: .utf8),
              !scriptSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw ExtensionStoreError.emptyScript
        }
        let module = ExtensionModule(
            manifestURL: scriptURLString,
            sourceName: entry.name,
            iconUrl: entry.iconURL?.absoluteString,
            authorName: nil,
            version: entry.version,
            language: entry.language,
            streamType: entry.mediaType,
            qualityType: nil,
            baseUrl: entry.baseURL,
            searchBaseUrl: nil,
            scriptUrl: scriptURLString,
            type: entry.mediaType,
            asyncJS: true,
            softsub: false,
            scriptSource: scriptSource,
            installedAt: Date()
        )
        if let idx = modules.firstIndex(where: { $0.id == module.id }) {
            modules[idx] = module
        } else {
            modules.append(module)
        }
        if activeModuleId == nil {
            activeModuleId = module.id
        }
        save()
        return module
    }

    @MainActor
    func refresh(_ module: ExtensionModule) async throws {
        _ = try await install(manifestURLString: module.manifestURL)
    }

    func remove(_ moduleId: String) {
        modules.removeAll { $0.id == moduleId }
        if activeModuleId == moduleId {
            activeModuleId = modules.first?.id
        }
        save()
    }

    // MARK: - Queries through active module

    func search(keyword: String, using module: ExtensionModule) async throws -> [ExtensionSearchResult] {
        try await runtime.search(module: module, keyword: keyword)
    }

    func episodes(for showHref: String, using module: ExtensionModule) async throws -> [ExtensionEpisode] {
        try await runtime.episodes(module: module, showHref: showHref)
    }

    func resolveStreams(for episodeHref: String, using module: ExtensionModule) async throws -> [StreamSource] {
        try await runtime.extractStreams(module: module, episodeHref: episodeHref)
    }

    // MARK: - Manga queries through extension module

    func browse(using module: ExtensionModule, page: Int = 1) async throws -> [ExtensionSearchResult] {
        try await runtime.browse(module: module, page: page)
    }

    func chapters(for mangaHref: String, using module: ExtensionModule) async throws -> [MangaChapter] {
        try await runtime.chapters(module: module, mangaHref: mangaHref)
    }

    func pages(for chapterHref: String, using module: ExtensionModule) async throws -> [MangaPage] {
        try await runtime.pages(module: module, chapterHref: chapterHref)
    }

    // MARK: - Networking & persistence

    private func fetchData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Animetail-iOS/0.2", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ExtensionStoreError.httpError(http.statusCode)
        }
        return data
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode([ExtensionModule].self, from: data)
        else { return }
        modules = decoded
    }

    private func save() {
        guard let data = try? encoder.encode(modules) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
