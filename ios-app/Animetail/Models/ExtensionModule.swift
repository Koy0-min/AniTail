import Foundation

/// A third-party Sora-compatible JavaScript extension module.
///
/// Mirrors the extension-bridge approach used by Dartotsu on iOS: Animetail
/// ships with no built-in streaming sources or media; users install their own
/// manifest URLs and the app evaluates the module's JavaScript inside Apple's
/// `JavaScriptCore` sandbox.
struct ExtensionModule: Codable, Identifiable, Hashable {
    var id: String { manifestURL }

    let manifestURL: String
    var sourceName: String
    var iconUrl: String?
    var authorName: String?
    var version: String?
    var language: String?
    var streamType: String?
    var qualityType: String?
    var baseUrl: String?
    var searchBaseUrl: String?
    var scriptUrl: String
    var type: String?
    var asyncJS: Bool
    var softsub: Bool
    /// Cached JavaScript source downloaded from `scriptUrl`.
    var scriptSource: String
    var installedAt: Date

    var iconImageURL: URL? {
        guard let iconUrl, !iconUrl.isEmpty else { return nil }
        return URL(string: iconUrl)
    }
}

/// Raw JSON schema for Sora-compatible extension manifests.
struct ExtensionManifestDTO: Decodable {
    struct Author: Decodable {
        let name: String?
        let icon: String?
    }

    let sourceName: String
    let iconUrl: String?
    let author: Author?
    let version: String?
    let language: String?
    let streamType: String?
    let qualityType: String?
    let baseUrl: String?
    let searchBaseUrl: String?
    let scriptUrl: String
    let type: String?
    let asyncJS: Bool?
    let softsub: Bool?
}

struct ExtensionSearchResult: Identifiable, Hashable, Decodable {
    var id: String { href }
    let title: String
    let image: String?
    let href: String

    var imageURL: URL? {
        guard let image, !image.isEmpty else { return nil }
        return URL(string: image)
    }
}

struct ExtensionEpisode: Identifiable, Hashable, Decodable {
    var id: String { "\(number)-\(href)" }
    let number: Double
    let href: String
    var title: String?

    var displayNumber: String {
        if number.rounded() == number {
            return String(Int(number))
        }
        return String(format: "%.1f", number)
    }

    var integerNumber: Int {
        Int(number.rounded(.down))
    }

    enum CodingKeys: String, CodingKey {
        case number
        case href
        case title
    }

    init(number: Double, href: String, title: String? = nil) {
        self.number = number
        self.href = href
        self.title = title
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        href = try container.decode(String.self, forKey: .href)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        if let doubleVal = try? container.decode(Double.self, forKey: .number) {
            number = doubleVal
        } else if let intVal = try? container.decode(Int.self, forKey: .number) {
            number = Double(intVal)
        } else if let strVal = try? container.decode(String.self, forKey: .number),
                  let parsed = Double(strVal) {
            number = parsed
        } else {
            number = 0
        }
    }
}

struct StreamSource: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    var headers: [String: String]
    var subtitleURL: URL?
    var quality: String?

    var isHLS: Bool {
        url.pathExtension.lowercased() == "m3u8"
            || url.absoluteString.lowercased().contains(".m3u8")
    }
}
