import Foundation
import Observation

enum RepoStoreError: LocalizedError {
    case invalidURL
    case http(Int)
    case unrecognizedFormat

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid HTTPS URL to an Aniyomi `index.min.json` or Sora/Mangayomi JS repo."
        case .http(let code):
            return "Repository returned HTTP \(code)."
        case .unrecognizedFormat:
            return "Could not parse this URL as an Aniyomi/Tachiyomi `index.min.json` or Sora/Mangayomi JS repo."
        }
    }
}

/// Manages added extension repositories (both Aniyomi/Tachiyomi `index.min.json`
/// repos and Sora/Mangayomi JS repos) and fetches their installable catalogs.
@Observable
final class RepoStore {
    private(set) var repos: [ExtensionRepo] = []
    private(set) var catalog: [RepoExtensionEntry] = []
    private(set) var isRefreshing = false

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

    init(fileName: String = "extension_repos.json") {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Animetail", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(fileName)
        load()
    }

    // MARK: - Repo management

    @MainActor
    func addRepo(urlString: String) async throws -> ExtensionRepo {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme == "https" || url.scheme == "http"
        else {
            throw RepoStoreError.invalidURL
        }

        let (kind, parsedName, entries) = try await fetchAndParse(url: url)
        let repo = ExtensionRepo(
            name: parsedName,
            url: trimmed,
            kind: kind,
            addedAt: Date()
        )

        if let idx = repos.firstIndex(where: { $0.id == repo.id }) {
            repos[idx] = repo
        } else {
            repos.append(repo)
        }
        save()

        catalog.removeAll { $0.repoURL == trimmed }
        catalog.append(contentsOf: entries)
        catalog.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return repo
    }

    @MainActor
    func removeRepo(_ repoId: String) {
        repos.removeAll { $0.id == repoId }
        catalog.removeAll { $0.repoURL == repoId }
        save()
    }

    @MainActor
    func refreshAll() async {
        guard !repos.isEmpty else {
            catalog = []
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }

        var fresh: [RepoExtensionEntry] = []
        for repo in repos {
            guard let url = URL(string: repo.url) else { continue }
            if let (_, _, entries) = try? await fetchAndParse(url: url) {
                fresh.append(contentsOf: entries)
            }
        }
        catalog = fresh.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Parsing Aniyomi `index.min.json` & Sora/Mangayomi JS Repos

    private func fetchAndParse(url: URL) async throws -> (ExtensionRepoKind, String, [RepoExtensionEntry]) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        req.setValue("AniTail-iOS/0.3", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RepoStoreError.http(http.statusCode)
        }

        let repoBase = url.deletingLastPathComponent().absoluteString
        let defaultName = url.host ?? "Extension Repo"

        // 1) Try Aniyomi / Tachiyomi `index.min.json` format (array of `{ name, pkg, apk, ... }`).
        if let aniyomiList = try? JSONDecoder().decode([AniyomiIndexEntryDTO].self, from: data),
           !aniyomiList.isEmpty {
            let entries = aniyomiList.map { item -> RepoExtensionEntry in
                let iconURL = URL(string: "\(repoBase)icon/\(item.pkg).png")
                let cleanName = item.name
                    .replacingOccurrences(of: "Aniyomi: ", with: "")
                    .replacingOccurrences(of: "Tachiyomi: ", with: "")
                return RepoExtensionEntry(
                    id: "apk::\(item.pkg)",
                    name: cleanName,
                    version: item.version ?? "1.0",
                    language: item.lang ?? "all",
                    iconURL: iconURL,
                    isNSFW: (item.nsfw ?? 0) != 0,
                    kind: .aniyomiRepo,
                    repoURL: url.absoluteString,
                    manifestURL: nil,
                    scriptURL: nil,
                    baseURL: item.sources?.first?.baseUrl,
                    mediaType: item.pkg.hasPrefix("eu.kanade.tachiyomi.animeextension.")
                        || item.name.lowercased().contains("aniyomi") ? "anime" : "manga",
                    pkgName: item.pkg,
                    apkName: item.apk,
                    sourceNames: (item.sources ?? []).compactMap(\.name)
                )
            }
            return (.aniyomiRepo, "\(defaultName) (Aniyomi/Tachiyomi)", entries)
        }

        // 2) Try Sora / Mangayomi JS repo array or envelope.
        if let jsList = try? JSONDecoder().decode([JSRepoEntryDTO].self, from: data),
           !jsList.isEmpty,
           jsList.contains(where: { $0.resolvedManifestURL != nil || $0.resolvedScriptURL != nil }) {
            let entries = mapJSEntries(jsList, repoURL: url.absoluteString)
            return (.jsRepo, "\(defaultName) (JS Repo)", entries)
        }

        if let envelope = try? JSONDecoder().decode(JSRepoEnvelopeDTO.self, from: data) {
            let list = envelope.modules ?? envelope.extensions ?? envelope.sources ?? []
            if !list.isEmpty {
                let entries = mapJSEntries(list, repoURL: url.absoluteString)
                return (.jsRepo, envelope.name ?? "\(defaultName) (JS Repo)", entries)
            }
        }

        throw RepoStoreError.unrecognizedFormat
    }

    private func mapJSEntries(_ list: [JSRepoEntryDTO], repoURL: String) -> [RepoExtensionEntry] {
        list.compactMap { item -> RepoExtensionEntry? in
            let manifest = item.resolvedManifestURL
            let script = item.resolvedScriptURL
            guard manifest != nil || script != nil else { return nil }
            let id = "js::\(manifest ?? script ?? item.displayName)"
            return RepoExtensionEntry(
                id: id,
                name: item.displayName,
                version: item.version ?? "1.0",
                language: item.resolvedLanguage,
                iconURL: item.iconUrl.flatMap { URL(string: $0) },
                isNSFW: item.isNsfw ?? false,
                kind: .jsRepo,
                repoURL: repoURL,
                manifestURL: manifest,
                scriptURL: script,
                baseURL: item.baseUrl,
                mediaType: item.resolvedType,
                pkgName: nil,
                apkName: nil,
                sourceNames: []
            )
        }
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode([ExtensionRepo].self, from: data)
        else { return }
        repos = decoded
    }

    private func save() {
        guard let data = try? encoder.encode(repos) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
