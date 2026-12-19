import Foundation
import Observation

/// Persistent local library and chapter read progress for extension-browsed manga.
@Observable
final class MangaLibraryStore {
    private(set) var entries: [SavedManga] = []

    private let fileURL: URL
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

    init(fileName: String = "manga_library.json") {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Animetail", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(fileName)
        load()
    }

    func entry(moduleId: String, href: String) -> SavedManga? {
        let key = "\(moduleId)::\(href)"
        return entries.first { $0.id == key }
    }

    func isSaved(moduleId: String, href: String) -> Bool {
        entry(moduleId: moduleId, href: href) != nil
    }

    func toggleSave(result: ExtensionSearchResult, sourceId: String, sourceName: String) {
        if let existing = entry(moduleId: sourceId, href: result.href) {
            remove(existing.id)
        } else {
            let item = SavedManga(
                moduleId: sourceId,
                sourceName: sourceName,
                title: result.title,
                href: result.href,
                coverImageURL: result.imageURL,
                lastReadChapterNumber: nil,
                lastReadChapterHref: nil,
                readChapterHrefs: [],
                addedAt: Date()
            )
            entries.insert(item, at: 0)
            save()
        }
    }

    func markChapterRead(
        result: ExtensionSearchResult,
        sourceId: String,
        sourceName: String,
        chapter: MangaChapter
    ) {
        let key = "\(sourceId)::\(result.href)"
        if let idx = entries.firstIndex(where: { $0.id == key }) {
            entries[idx].readChapterHrefs.insert(chapter.href)
            entries[idx].lastReadChapterNumber = chapter.number
            entries[idx].lastReadChapterHref = chapter.href
        } else {
            let item = SavedManga(
                moduleId: sourceId,
                sourceName: sourceName,
                title: result.title,
                href: result.href,
                coverImageURL: result.imageURL,
                lastReadChapterNumber: chapter.number,
                lastReadChapterHref: chapter.href,
                readChapterHrefs: [chapter.href],
                addedAt: Date()
            )
            entries.insert(item, at: 0)
        }
        save()
    }

    func isChapterRead(moduleId: String, mangaHref: String, chapterHref: String) -> Bool {
        entry(moduleId: moduleId, href: mangaHref)?.readChapterHrefs.contains(chapterHref) == true
    }

    func remove(_ id: String) {
        entries.removeAll { $0.id == id }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode([SavedManga].self, from: data)
        else { return }
        entries = decoded
    }

    private func save() {
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
