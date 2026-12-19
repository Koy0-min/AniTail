import Foundation

enum ExtensionRepoKind: String, Codable {
    /// Sora or Mangayomi JavaScript extension index (runs 100% on-device in JavaScriptCore).
    case jsRepo
    /// Aniyomi / Tachiyomi / Mihon `index.min.json` APK repository (runs via Bridge Server).
    case aniyomiRepo

    var badge: String {
        switch self {
        case .jsRepo: return "JS · On-Device"
        case .aniyomiRepo: return "APK → JAR · On-Device"
        }
    }
}

struct ExtensionRepo: Codable, Identifiable, Hashable {
    var id: String { url }
    var name: String
    let url: String
    var kind: ExtensionRepoKind
    var addedAt: Date
}

/// A single installable extension listed inside either a JS repo or an Aniyomi/Tachiyomi repo.
struct RepoExtensionEntry: Identifiable, Hashable {
    let id: String
    let name: String
    let version: String
    let language: String
    let iconURL: URL?
    let isNSFW: Bool
    let kind: ExtensionRepoKind
    let repoURL: String
    /// For JS repos: direct manifest URL or inline script URL.
    let manifestURL: String?
    let scriptURL: String?
    let baseURL: String?
    let mediaType: String?
    /// For Aniyomi / Tachiyomi repos: Android package name & APK filename.
    let pkgName: String?
    let apkName: String?
    let sourceNames: [String]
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

// MARK: - Sora / Mangayomi JS Repo DTO

struct JSRepoEntryDTO: Decodable {
    let sourceName: String?
    let name: String?
    let iconUrl: String?
    let version: String?
    let language: String?
    let lang: String?
    let isNsfw: Bool?
    let manifestUrl: String?
    let jsonUrl: String?
    let url: String?
    let scriptUrl: String?
    let sourceCodeUrl: String?
    let baseUrl: String?
    let type: String?
    let itemType: Int?

    var displayName: String {
        sourceName ?? name ?? "Unnamed Extension"
    }

    var resolvedLanguage: String {
        language ?? lang ?? "all"
    }

    var resolvedManifestURL: String? {
        manifestUrl ?? jsonUrl ?? (url?.hasSuffix(".json") == true ? url : nil)
    }

    var resolvedScriptURL: String? {
        scriptUrl ?? sourceCodeUrl ?? (url?.hasSuffix(".js") == true ? url : nil)
    }

    var resolvedType: String? {
        if let type, !type.isEmpty { return type }
        switch itemType {
        case 0: return "manga"
        case 1: return "anime"
        case 2: return "novel"
        default: return nil
        }
    }
}

struct JSRepoEnvelopeDTO: Decodable {
    let name: String?
    let modules: [JSRepoEntryDTO]?
    let extensions: [JSRepoEntryDTO]?
    let sources: [JSRepoEntryDTO]?
}
