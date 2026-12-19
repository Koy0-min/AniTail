import AuthenticationServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Presentation anchor for `ASWebAuthenticationSession` backed by the active
/// foreground `UIWindowScene`'s key window so the OAuth sheet presents reliably
/// on iOS 17+.
final class AuthPresentationShim: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = AuthPresentationShim()

    @MainActor
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let keyWindow = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first {
            return keyWindow
        }
        return ASPresentationAnchor()
    }
}

struct SettingsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(TrackingStore.self) private var tracking
    @Environment(ExtensionStore.self) private var extensions
    @Environment(HistoryStore.self) private var history
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.system

    @State private var authSession: ASWebAuthenticationSession?
    @State private var isSigningIn = false
    @State private var isSigningInMAL = false
    @State private var isImporting = false

    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false

    @State private var showSignOutConfirmation = false
    @State private var showMALSignOutConfirmation = false

    @State private var exportDocument: AnimetailBackupDocument?
    @State private var showExporter = false
    @State private var showImporter = false

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "—"
    }

    var body: some View {
        NavigationStack {
            List {
                extensionsSection
                anilistSection
                malSection
                dataSection
                appearanceSection
                aboutSection
                portedSection
            }
            .navigationTitle("Settings")
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
        .confirmationDialog(
            "Sign out of AniList?",
            isPresented: $showSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) {
                tracking.signOut()
            }
        } message: {
            Text("Your AniList list stays on anilist.co — it just stops syncing from this device.")
        }
        .confirmationDialog(
            "Sign out of MyAnimeList?",
            isPresented: $showMALSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) {
                tracking.signOutMAL()
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "animetail-backup"
        ) { result in
            switch result {
            case .success:
                presentAlert(title: "Backup Exported", message: "Saved your library, history, and extensions.")
            case .failure(let error):
                presentAlert(title: "Export Failed", message: error.localizedDescription)
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json]
        ) { result in
            switch result {
            case .success(let url):
                Task {
                    do {
                        let summary = try await BackupManager.restore(
                            from: url,
                            library: library,
                            history: history,
                            extensions: extensions
                        )
                        presentAlert(title: "Backup Restored", message: summary)
                    } catch {
                        presentAlert(title: "Restore Failed", message: error.localizedDescription)
                    }
                }
            case .failure(let error):
                presentAlert(title: "Import Failed", message: error.localizedDescription)
            }
        }
    }

    // MARK: - Extensions

    private var extensionsSection: some View {
        Section {
            NavigationLink {
                ExtensionsView()
            } label: {
                HStack {
                    Label("JS Extensions", systemImage: "puzzlepiece.extension")
                    Spacer()
                    Text(extensions.activeModule?.sourceName ?? "None")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Sources")
        } footer: {
            Text("Install Sora-compatible JavaScript modules to load episodes, download, and play streams in-app.")
        }
    }

    // MARK: - AniList

    private var anilistSection: some View {
        Section {
            if tracking.isSignedIn {
                signedInRow(name: tracking.username ?? "Signed in", service: "AniList")
                Button {
                    importFromAniList()
                } label: {
                    if isImporting {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Importing library…")
                        }
                    } else {
                        Label("Import list from AniList", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(isImporting)

                Button("Sign out", role: .destructive) {
                    showSignOutConfirmation = true
                }
            } else {
                Button {
                    startAniListSignIn()
                } label: {
                    Label(
                        isSigningIn ? "Signing in…" : "Sign in with AniList",
                        systemImage: isSigningIn ? "hourglass" : "person.crop.circle"
                    )
                }
                .disabled(!AniListTracker.hasClientId || isSigningIn)
            }
        } header: {
            Text("AniList")
        } footer: {
            Text(anilistFooter)
        }
    }

    // MARK: - MyAnimeList

    private var malSection: some View {
        Section {
            if tracking.isMALSignedIn {
                signedInRow(name: tracking.malUsername ?? "Signed in", service: "MyAnimeList")
                Button("Sign out", role: .destructive) {
                    showMALSignOutConfirmation = true
                }
            } else {
                Button {
                    startMALSignIn()
                } label: {
                    Label(
                        isSigningInMAL ? "Signing in…" : "Sign in with MyAnimeList",
                        systemImage: isSigningInMAL ? "hourglass" : "person.crop.circle"
                    )
                }
                .disabled(!MyAnimeListTracker.hasClientId || isSigningInMAL)
            }
        } header: {
            Text("MyAnimeList")
        } footer: {
            Text(malFooter)
        }
    }

    // MARK: - History & Backup (Aidoku-style)

    private var dataSection: some View {
        Section("History & Backup") {
            NavigationLink {
                HistoryView()
            } label: {
                HStack {
                    Label("Watch History", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Text("\(history.items.count)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                let backup = BackupManager.createBackup(
                    library: library,
                    history: history,
                    extensions: extensions
                )
                exportDocument = AnimetailBackupDocument(backup: backup)
                showExporter = true
            } label: {
                Label("Export Backup (.json)", systemImage: "square.and.arrow.up")
            }

            Button {
                showImporter = true
            } label: {
                Label("Restore from Backup", systemImage: "square.and.arrow.down")
            }
        }
    }

    // MARK: - Appearance & About

    private var appearanceSection: some View {
        Section {
            Picker("Theme", selection: $appearanceMode) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
        } header: {
            Text("Appearance")
        }
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version", value: appVersion)
            LabeledContent("Build", value: "SwiftUI rewrite (v0.3)")
            Link(destination: URL(string: "https://github.com/Animetailapp/Animetail")!) {
                Label("Source on GitHub", systemImage: "link")
            }
        }
    }

    private var portedSection: some View {
        Section {
            Label("Simkl / TMDB tracking", systemImage: "person.crop.circle.badge.questionmark")
            Label("Chromecast / AirPlay extras", systemImage: "tv.badge.wifi")
        } header: {
            Text("Not ported yet")
        }
    }

    // MARK: - Helpers

    private func signedInRow(name: String, service: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                Text("Connected to \(service)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private var anilistFooter: String {
        if tracking.isSignedIn {
            return "Status and episode progress sync automatically, or pull your AniList library above."
        }
        if !AniListTracker.hasClientId {
            return "Set AniListTracker.clientId (redirect: animetail://anilist-auth) to enable sign-in."
        }
        return "Sign in to sync your anime library with AniList."
    }

    private var malFooter: String {
        if tracking.isMALSignedIn {
            return "Library progress pushes to MyAnimeList automatically."
        }
        if !MyAnimeListTracker.hasClientId {
            return "Set MyAnimeListTracker.clientId (redirect: animetail://mal-auth) to enable sign-in."
        }
        return "Sign in with OAuth 2.0 PKCE to sync with MyAnimeList."
    }

    private func presentAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        showAlert = true
    }

    private func importFromAniList() {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let count = try await tracking.importLibrary(into: library)
                presentAlert(title: "AniList Sync", message: "Synced \(count) anime entries into your library.")
            } catch {
                presentAlert(title: "AniList Sync", message: error.localizedDescription)
            }
        }
    }

    private func startAniListSignIn() {
        isSigningIn = true
        let session = ASWebAuthenticationSession(
            url: tracking.authenticationURL,
            callbackURLScheme: AniListTracker.callbackScheme
        ) { callbackURL, error in
            Task { @MainActor in
                authSession = nil
                isSigningIn = false
                if let callbackURL {
                    do {
                        try await tracking.completeSignIn(callbackURL: callbackURL)
                    } catch {
                        presentAlert(title: "AniList Sign-In", message: error.localizedDescription)
                    }
                } else if let error, !Self.isCancellation(error) {
                    presentAlert(title: "AniList Sign-In", message: error.localizedDescription)
                }
            }
        }
        authSession = session
        session.presentationContextProvider = AuthPresentationShim.shared
        session.start()
    }

    private func startMALSignIn() {
        isSigningInMAL = true
        Task {
            let url = await tracking.malAuthenticationURL()
            await MainActor.run {
                let session = ASWebAuthenticationSession(
                    url: url,
                    callbackURLScheme: MyAnimeListTracker.callbackScheme
                ) { callbackURL, error in
                    Task { @MainActor in
                        authSession = nil
                        isSigningInMAL = false
                        if let callbackURL {
                            do {
                                try await tracking.completeMALSignIn(callbackURL: callbackURL)
                            } catch {
                                presentAlert(title: "MyAnimeList Sign-In", message: error.localizedDescription)
                            }
                        } else if let error, !Self.isCancellation(error) {
                            presentAlert(title: "MyAnimeList Sign-In", message: error.localizedDescription)
                        }
                    }
                }
                authSession = session
                session.presentationContextProvider = AuthPresentationShim.shared
                session.start()
            }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.code == 1, nsError.domain.contains("ASWebAuthentication") {
            return true
        }
        return nsError.localizedDescription.lowercased().contains("cancel")
    }
}

#Preview {
    SettingsView()
        .environment(LibraryStore())
        .environment(TrackingStore())
        .environment(ExtensionStore())
        .environment(HistoryStore())
}
