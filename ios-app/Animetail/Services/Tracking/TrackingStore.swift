import Foundation
import Observation

/// UI-facing tracking state for AniList and MyAnimeList (Aidoku-style).
@Observable
final class TrackingStore {
    private let anilist = AniListTracker.shared
    private let mal = MyAnimeListTracker.shared

    private(set) var username: String?
    private(set) var isSignedIn: Bool

    private(set) var malUsername: String?
    private(set) var isMALSignedIn: Bool

    init() {
        isSignedIn = anilist.isLoggedIn
        isMALSignedIn = mal.isLoggedIn
    }

    // MARK: - AniList

    var authenticationURL: URL { anilist.authenticationURL() }

    @MainActor
    func completeSignIn(callbackURL: URL) async throws {
        try await anilist.handleCallback(url: callbackURL)
        isSignedIn = true
        await refreshUsername()
    }

    @MainActor
    func refreshUsername() async {
        if isSignedIn {
            do {
                username = try await anilist.username()
            } catch {
                // Non-fatal
            }
        }
        if isMALSignedIn {
            do {
                malUsername = try await mal.username()
            } catch {
                // Non-fatal
            }
        }
    }

    @MainActor
    func signOut() {
        Task { await anilist.logout() }
        isSignedIn = false
        username = nil
    }

    // MARK: - MyAnimeList

    func malAuthenticationURL() async -> URL {
        await mal.authenticationURL()
    }

    @MainActor
    func completeMALSignIn(callbackURL: URL) async throws {
        try await mal.handleCallback(url: callbackURL)
        isMALSignedIn = true
        await refreshUsername()
    }

    @MainActor
    func signOutMAL() {
        Task { await mal.logout() }
        isMALSignedIn = false
        malUsername = nil
    }

    // MARK: - Syncing

    /// Pushes a library entry's status + episode progress to all connected trackers.
    @MainActor
    func sync(_ entry: LibraryEntry) async {
        if isSignedIn && entry.isTrackedOnAniList {
            do {
                try await anilist.save(entry)
            } catch {
                print("Animetail: AniList sync failed — \(error.localizedDescription)")
            }
        }
        if isMALSignedIn {
            do {
                try await mal.sync(
                    title: entry.title,
                    status: entry.status,
                    episodesWatched: entry.episodesWatched
                )
            } catch {
                print("Animetail: MAL sync failed — \(error.localizedDescription)")
            }
        }
    }

    /// First-time AniList track; throws so the calling UI can surface the error.
    @MainActor
    func track(_ entry: LibraryEntry) async throws {
        try await anilist.save(entry)
    }

    /// Pulls the user's AniList anime list into the local library.
    @MainActor
    func importLibrary(into library: LibraryStore) async throws -> Int {
        let remoteEntries = try await anilist.fetchUserList()
        for remote in remoteEntries {
            library.upsertFromAniList(
                animeId: remote.animeId,
                title: remote.title,
                coverImageURL: remote.coverImageURL,
                totalEpisodes: remote.totalEpisodes,
                status: remote.status,
                episodesWatched: remote.episodesWatched
            )
        }
        return remoteEntries.count
    }
}
