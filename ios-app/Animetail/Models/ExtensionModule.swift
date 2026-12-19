import Foundation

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
