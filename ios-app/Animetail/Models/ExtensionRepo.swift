import Foundation

enum ExtensionRepoKind: String, Codable {
    /// Aniyomi / Tachiyomi / Mihon `index.min.json` repository (converted `.apk` -> `.jar` on-device).
    case aniyomiRepo

    var badge: String {
        "APK → JAR · On-Device"
    }
}

struct ExtensionRepo: Codable, Identifiable, Hashable {
    var id: String { url }
    var name: String
    let url: String
    var kind: ExtensionRepoKind
    var addedAt: Date
}

/// A single installable extension listed inside an Aniyomi / Tachiyomi `index.min.json` repository.
struct RepoExtensionEntry: Identifiable, Hashable {
    let id: String
    let name: String
    let version: String
    let language: String
    let iconURL: URL?
    let isNSFW: Bool
    let kind: ExtensionRepoKind
    let repoURL: String
    let baseURL: String?
    let mediaType: String
    let pkgName: String?
    let apkName: String?
    let sourceNames: [String]

    var isAnime: Bool {
        pkgName?.hasPrefix("eu.kanade.tachiyomi.animeextension.") == true
            || mediaType.lowercased() == "anime"
    }
}

// MARK: - Aniyomi / Tachiyomi `index.min.json` DTO

struct AniyomiIndexEntryDTO: Decodable {
    struct SourceDTO: Decodable {
        let name: String?
        let lang: String?
        let id: String?
        let baseUrl: String?
    }

    let name: String
    let pkg: String
    let apk: String
    let lang: String?
    let version: String?
    let nsfw: Int?
    let sources: [SourceDTO]?
}
