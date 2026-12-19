import Foundation
import Observation

enum BridgeError: LocalizedError {
    case notConfigured
    case invalidURL
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Configure your Bridge Server URL first in Settings → Extensions → Bridge."
        case .invalidURL:
            return "Invalid Bridge Server URL."
        case .http(let code):
            return "Bridge Server returned HTTP \(code)."
        }
    }
}

struct BridgeSource: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let lang: String
    let iconUrl: String?
    let supportsLatest: Bool?
}

struct BridgeMangaItem: Codable, Identifiable, Hashable {
    let id: Int
    let title: String
    let thumbnailUrl: String?
    let sourceId: String?
    let url: String?
}

struct BridgeChapterItem: Codable, Identifiable, Hashable {
    var id: Int { index }
    let index: Int
    let name: String
    let chapterNumber: Double?
    let pageCount: Int?
    let read: Bool?
}

/// Connects AniTail on iOS to a self-hosted Suwayomi / Aniyomi-compatible
/// bridge server (running the JVM + AndroidCompat `.apk` engine on PC/VPS).
@Observable
final class SuwayomiBridgeClient {
    var serverURLString: String {
        didSet {
            UserDefaults.standard.set(serverURLString, forKey: Self.urlKey)
        }
    }

    private(set) var isConnected = false
    private(set) var sources: [BridgeSource] = []
    private(set) var lastStatusMessage: String?

    private static let urlKey = "Bridge.suwayomiURL"

    init() {
        serverURLString = UserDefaults.standard.string(forKey: Self.urlKey) ?? ""
    }

    var isConfigured: Bool {
        normalizedBaseURL != nil
    }

    var normalizedBaseURL: URL? {
        let trimmed = serverURLString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme == "http" || url.scheme == "https"
        else { return nil }
        return url
    }

    func absoluteURL(path: String?) -> URL? {
        guard let base = normalizedBaseURL, let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return URL(string: path)
        }
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        return URL(string: base.absoluteString + cleanPath)
    }

    // MARK: - Connection & Extensions

    @MainActor
    func testConnectionAndLoadSources() async throws {
        let data = try await request(path: "/api/v1/source/list")
        let decoded = try JSONDecoder().decode([BridgeSource].self, from: data)
        sources = decoded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        isConnected = true
        lastStatusMessage = "Connected · \(sources.count) source(s) available"
    }

    @MainActor
    func installExtension(pkgName: String) async throws {
        let encoded = pkgName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? pkgName
        _ = try await request(path: "/api/v1/extension/install/\(encoded)")
        try? await testConnectionAndLoadSources()
    }

    @MainActor
    func uninstallExtension(pkgName: String) async throws {
        let encoded = pkgName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? pkgName
        _ = try await request(path: "/api/v1/extension/uninstall/\(encoded)")
        try? await testConnectionAndLoadSources()
    }

    // MARK: - Browsing & Reading

    private struct MangaPageResponse: Decodable {
        let mangaList: [BridgeMangaItem]
    }

    func browse(sourceId: String, popular: Bool = true, page: Int = 1) async throws -> [BridgeMangaItem] {
        let endpoint = popular ? "popular" : "latest"
        let data = try await request(path: "/api/v1/source/\(sourceId)/\(endpoint)/\(page)")
        return try JSONDecoder().decode(MangaPageResponse.self, from: data).mangaList
    }

    func search(sourceId: String, query: String, page: Int = 1) async throws -> [BridgeMangaItem] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let data = try await request(path: "/api/v1/source/\(sourceId)/search?searchTerm=\(encoded)&pageNum=\(page)")
        return try JSONDecoder().decode(MangaPageResponse.self, from: data).mangaList
    }

    func chapters(mangaId: Int) async throws -> [BridgeChapterItem] {
        let data = try await request(path: "/api/v1/manga/\(mangaId)/chapters?onlineFetch=true")
        let list = try JSONDecoder().decode([BridgeChapterItem].self, from: data)
        return list.sorted { ($0.chapterNumber ?? Double($0.index)) < ($1.chapterNumber ?? Double($1.index)) }
    }

    func chapterDetail(mangaId: Int, chapterIndex: Int) async throws -> BridgeChapterItem {
        let data = try await request(path: "/api/v1/manga/\(mangaId)/chapter/\(chapterIndex)")
        return try JSONDecoder().decode(BridgeChapterItem.self, from: data)
    }

    func pageURLs(mangaId: Int, chapterIndex: Int, pageCount: Int) -> [MangaPage] {
        guard let base = normalizedBaseURL, pageCount > 0 else { return [] }
        return (0..<pageCount).compactMap { idx in
            guard let url = URL(string: "\(base.absoluteString)/api/v1/manga/\(mangaId)/chapter/\(chapterIndex)/page/\(idx)") else {
                return nil
            }
            return MangaPage(index: idx, url: url, headers: [:])
        }
    }

    // MARK: - HTTP

    private func request(path: String, method: String = "GET") async throws -> Data {
        guard let base = normalizedBaseURL else {
            throw BridgeError.notConfigured
        }
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: base.absoluteString + cleanPath) else {
            throw BridgeError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 25
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw BridgeError.http(http.statusCode)
        }
        return data
    }
}
