import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Portable JSON backup format (inspired by Aidoku's `BackupManager`).
struct AnimetailBackup: Codable {
    let schemaVersion: Int
    let exportedAt: Date
    let library: [LibraryEntry]
    let history: [WatchHistoryItem]
    let extensionManifestURLs: [String]
}

/// SwiftUI `FileDocument` wrapper for exporting/importing `.json` backups via
/// the native iOS Files sheet.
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
        extensions: ExtensionStore
    ) -> AnimetailBackup {
        AnimetailBackup(
            schemaVersion: 1,
            exportedAt: Date(),
            library: library.entries,
            history: history.items,
            extensionManifestURLs: extensions.modules.map(\.manifestURL)
        )
    }

    @MainActor
    static func restore(
        from fileURL: URL,
        library: LibraryStore,
        history: HistoryStore,
        extensions: ExtensionStore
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

        var installedModules = 0
        for manifestURL in backup.extensionManifestURLs {
            if !extensions.modules.contains(where: { $0.manifestURL == manifestURL }) {
                if (try? await extensions.install(manifestURLString: manifestURL)) != nil {
                    installedModules += 1
                }
            }
        }

        return "Restored \(backup.library.count) library entries, \(backup.history.count) history items, and \(installedModules) extension(s)."
    }
}
