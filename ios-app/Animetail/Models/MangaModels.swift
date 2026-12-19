import Foundation

enum MangaReadingMode: String, Codable, CaseIterable, Identifiable {
    case vertical
    case continuousVertical
    case pagedRTL
    case pagedLTR

    var id: String { rawValue }

    var label: String {
        switch self {
        case .vertical: return "Webtoon (Long Strip)"
        case .continuousVertical: return "Continuous Vertical"
        case .pagedRTL: return "Paged (Right to Left)"
        case .pagedLTR: return "Paged (Left to Right)"
        }
    }

    var shortLabel: String {
        switch self {
        case .vertical: return "Webtoon"
        case .continuousVertical: return "Vertical"
        case .pagedRTL: return "RTL"
        case .pagedLTR: return "LTR"
        }
    }

    var systemImage: String {
        switch self {
        case .vertical: return "arrow.up.and.down.text.horizontal"
        case .continuousVertical: return "rectangle.split.1x2"
        case .pagedRTL: return "book.pages"
        case .pagedLTR: return "book.pages.fill"
        }
    }
}

struct MangaChapter: Identifiable, Hashable, Decodable {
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

    enum CodingKeys: String, CodingKey {
        case number
        case chapter
        case href
        case url
        case link
        case title
        case name
    }

    init(number: Double, href: String, title: String? = nil) {
        self.number = number
        self.href = href
        self.title = title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        href = (try? c.decode(String.self, forKey: .href))
            ?? (try? c.decode(String.self, forKey: .url))
            ?? (try? c.decode(String.self, forKey: .link))
            ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title))
            ?? (try? c.decodeIfPresent(String.self, forKey: .name))

        if let d = try? c.decode(Double.self, forKey: .number) {
            number = d
        } else if let i = try? c.decode(Int.self, forKey: .number) {
            number = Double(i)
        } else if let s = try? c.decode(String.self, forKey: .number), let parsed = Double(s) {
            number = parsed
        } else if let d = try? c.decode(Double.self, forKey: .chapter) {
            number = d
        } else if let s = try? c.decode(String.self, forKey: .chapter), let parsed = Double(s) {
            number = parsed
        } else {
            number = 0
        }
    }
}

struct MangaPage: Identifiable, Hashable {
    var id: String { "\(index)-\(url.absoluteString)" }
    let index: Int
    let url: URL
    var headers: [String: String]
}

/// A manga saved to the user's local library from an installed on-device extension.
struct SavedManga: Codable, Identifiable, Hashable {
    var id: String { "\(moduleId)::\(href)" }

    let moduleId: String
    var sourceName: String
    var title: String
    var href: String
    var coverImageURL: URL?
    var lastReadChapterNumber: Double?
    var lastReadChapterHref: String?
    var readChapterHrefs: Set<String>
    var addedAt: Date
}
