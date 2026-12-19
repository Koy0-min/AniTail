import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Portable JSON backup format for AniTail library, watch history, and extension repos.
struct AnimetailBackup: Codable {
    let schemaVersion: Int
    let exportedAt: Date
    let library: [LibraryEntry]
    let history: [WatchHistoryItem]
    let repoURLs: [String]
}

struct AnimetailBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var backup: AnimetailBackup

    init(backup: AnimetailBackup) {
        self.backup = backup
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        backup = try decoder.decode(AnimetailBackup.self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)
        return FileWrapper(regularFileWithContents: data)
    }
}

enum BackupManager {
    @MainActor
    static func createBackup(
        library: LibraryStore,
        history: HistoryStore,
        repoStore: RepoStore
    ) -> AnimetailBackup {
        AnimetailBackup(
            schemaVersion: 2,
            exportedAt: Date(),
            library: library.entries,
            history: history.items,
            repoURLs: repoStore.repos.map(\.url)
        )
    }

    @MainActor
    static func restore(
        from fileURL: URL,
        library: LibraryStore,
        history: HistoryStore,
        repoStore: RepoStore
    ) async throws -> String {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { fileURL.stopAccessingSecurityScopedResource() }
        }

        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(AnimetailBackup.self, from: data)

        library.mergeFromBackup(backup.library)
        history.replaceAll(with: backup.history)

        var addedRepos = 0
        for url in backup.repoURLs {
            if !repoStore.repos.contains(where: { $0.url == url }) {
                if (try? await repoStore.addRepo(urlString: url)) != nil {
                    addedRepos += 1
                }
            }
        }

        return "Restored \(backup.library.count) library entries, \(backup.history.count) history items, and \(addedRepos) repo(s)."
    }
}
