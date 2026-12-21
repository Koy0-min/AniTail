import AuthenticationServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Presentation anchor for `ASWebAuthenticationSession` backed by the active
/// foreground `UIWindowScene`'s key window so OAuth sheets present reliably on iOS 17+.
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

/// Android Aniyomi / Animetail-style "More" & Settings hub.
struct SettingsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(TrackingStore.self) private var tracking
    @Environment(RepoStore.self) private var repoStore
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(DownloadManager.self) private var downloads
    @Environment(HistoryStore.self) private var history

    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.system
    @AppStorage("showNSFWExtensions") private var showNSFW = false
    @AppStorage(MoreKeys.navStyle) private var navStyle = NavStyle.moveHistoryToMore

    // Player Engine & mpv Preferences
    @AppStorage("playerEngine") private var playerEngine = PlayerEngineType.mpv
    @AppStorage("mpvHwdec") private var mpvHwdec = MPVHardwareDecoding.autoSafe
    @AppStorage("mpvVideoProfile") private var mpvVideoProfile = MPVVideoProfile.fast
    @AppStorage("mpvDeband") private var mpvDeband: Bool = false
    @AppStorage("mpvAudioDelay") private var mpvAudioDelay: Double = 0
    @AppStorage("mpvSubtitleDelay") private var mpvSubtitleDelay: Double = 0
    @AppStorage("mpvOverrideAssStyles") private var mpvOverrideAssStyles: Bool = false
    @AppStorage("mpvCustomConf") private var mpvCustomConf: String = ""

    // Player Preferences
    @AppStorage("playerDefaultSpeed") private var defaultSpeed: Double = 1.0
    @AppStorage("playerSkipSeconds") private var skipSeconds: Int = 85
    @AppStorage("playerDoubleTapSeconds") private var doubleTapSeconds: Int = 10
    @AppStorage("playerAutoNext") private var autoNext: Bool = true
    @AppStorage("playerShowSkipIntro") private var showSkipIntro: Bool = true
    @AppStorage("playerBrightnessVolumeGestures") private var brightnessVolumeGestures: Bool = true
    @AppStorage("playerHorizontalSeekGesture") private var horizontalSeekGesture: Bool = true
    @AppStorage("playerLongPressBoost") private var longPressBoost: Bool = true
    @AppStorage("playerAspectMode") private var aspectMode = PlayerAspectMode.fit
    @AppStorage("playerKeepScreenOn") private var playerKeepScreenOn: Bool = true
    @AppStorage("playerSubtitleSize") private var subtitleSize: Double = 18
    @AppStorage("playerSubtitleColor") private var subtitleColor = SubtitleTextColor.white
    @AppStorage("playerSubtitleBold") private var subtitleBold: Bool = true
    @AppStorage("playerSubtitleShadow") private var subtitleShadow: Bool = true
    @AppStorage("playerSubtitleBgOpacity") private var subtitleBgOpacity: Double = 0.65

    // Reader Preferences
    @AppStorage("mangaReadingMode") private var readingMode = MangaReadingMode.vertical
    @AppStorage("readerBackground") private var readerBackground = ReaderBackground.black
    @AppStorage("readerTapZoneMode") private var tapZoneMode = ReaderTapZoneMode.defaultZones
    @AppStorage("readerInvertTapZones") private var invertTapZones = false
    @AppStorage("readerShowPageNumber") private var showPageNumber = true
    @AppStorage("readerKeepScreenOn") private var keepScreenOn = true
    @AppStorage("readerWebtoonPadding") private var webtoonPadding: Double = 0
    @AppStorage("readerColorFilter") private var colorFilter = ReaderColorFilter.none
    @AppStorage("readerCustomDimmer") private var customDimmer: Double = 0
    @AppStorage("readerDoubleTapZoom") private var doubleTapZoom = true

    // Advanced / Networking Preferences
    @AppStorage(CloudflareSolver.userAgentDefaultsKey) private var defaultUserAgent: String = CloudflareSolver.defaultUserAgent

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
    @State private var showUserAgentEditor = false
    @State private var editingUserAgent = ""

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.0"
    }

    enum Page { case data, player, about }

    /// When set, shows that sub-page directly (More → Player settings / Data / About).
    var page: Page? = nil

    var body: some View {
        Group {
            switch page {
            case .data: dataSettingsPage
            case .player: playerSettingsPage
            case .about: aboutSettingsPage
            case nil: mainSettingsList
            }
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
        .confirmationDialog("Sign out of AniList?", isPresented: $showSignOutConfirmation, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { tracking.signOut() }
        }
        .confirmationDialog("Sign out of MyAnimeList?", isPresented: $showMALSignOutConfirmation, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { tracking.signOutMAL() }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "anitail-backup"
        ) { result in
            switch result {
            case .success:
                presentAlert(title: "Backup Exported", message: "Saved your library, history, and extension repos.")
            case .failure(let error):
                presentAlert(title: "Export Failed", message: error.localizedDescription)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                Task {
                    do {
                        let summary = try await BackupManager.restore(
                            from: url,
                            library: library,
                            history: history,
                            repoStore: repoStore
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


    /// Port of Android `SettingsMainScreen` (same order and summaries).
    private var mainSettingsList: some View {
        List {
            NavigationLink { appearanceSettingsPage } label: {
                MoreRow(title: "Appearance", subtitle: "Theme, date & time format", icon: "paintpalette")
            }
            NavigationLink { readerSettingsPage } label: {
                MoreRow(title: "Reader", subtitle: "Reading mode, display, navigation", icon: "book.pages")
            }
            NavigationLink { playerSettingsPage } label: {
                MoreRow(title: "Player", subtitle: "Internal player, gestures, decoders, subtitles", icon: "play.rectangle")
            }
            NavigationLink { trackingSettingsPage } label: {
                MoreRow(
                    title: "Tracking",
                    subtitle: tracking.isSignedIn || tracking.isMALSignedIn ? "Connected" : "One-way progress sync, enhanced sync",
                    icon: "arrow.triangle.2.circlepath"
                )
            }
            NavigationLink { ExtensionsView() } label: {
                MoreRow(title: "Browse", subtitle: "Sources, extensions, global search", icon: "safari")
            }
            NavigationLink { dataSettingsPage } label: {
                MoreRow(title: "Data and storage", subtitle: "Manual & automatic backups, storage space", icon: "externaldrive")
            }
            NavigationLink { advancedSettingsPage } label: {
                MoreRow(title: "Advanced", subtitle: "Networking, user agent, cookies", icon: "wrench.and.screwdriver")
            }
            NavigationLink { LogsView() } label: {
                MoreRow(title: "Logs", subtitle: "App & JVM diagnostic logs, crash reports", icon: "doc.text.magnifyingglass")
            }
            NavigationLink { aboutSettingsPage } label: {
                MoreRow(title: "About", icon: "info.circle")
            }
        }
        .navigationTitle("Settings")
    }

    private var advancedSettingsPage: some View {
        Form {
            Section("Networking") {
                Button {
                    Task {
                        await jvmHost.clearCookies()
                        presentAlert(title: "Cookies Cleared", message: "Cleared WebView and extension host cookies.")
                    }
                } label: {
                    Text("Clear cookies")
                }

                Button {
                    editingUserAgent = defaultUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? CloudflareSolver.defaultUserAgent
                        : defaultUserAgent
                    showUserAgentEditor = true
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Default user agent string")
                            .foregroundStyle(.primary)
                        Text(defaultUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? CloudflareSolver.defaultUserAgent : defaultUserAgent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showUserAgentEditor) {
            NavigationStack {
                Form {
                    Section("Default user agent string") {
                        TextEditor(text: $editingUserAgent)
                            .font(.footnote.monospaced())
                            .frame(minHeight: 110)
                    }
                    Section {
                        Button("Reset to default") {
                            editingUserAgent = CloudflareSolver.defaultUserAgent
                        }
                    }
                }
                .navigationTitle("User Agent")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showUserAgentEditor = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let trimmed = editingUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
                            let finalUA = trimmed.isEmpty ? CloudflareSolver.defaultUserAgent : trimmed
                            defaultUserAgent = finalUA
                            showUserAgentEditor = false
                            Task { await jvmHost.setUserAgent(finalUA) }
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
        }
    }

    // MARK: - Sub-pages

    private var appearanceSettingsPage: some View {
        Form {
            Section("Theme") {
                Picker("App Theme", selection: $appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Section("Navigation") {
                Picker("Bottom navigation", selection: $navStyle) {
                    ForEach(NavStyle.allCases) { Text($0.label).tag($0) }
                }
            }

            Section("Browse") {
                Toggle("Show NSFW Extensions in Repos", isOn: $showNSFW)
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var playerSettingsPage: some View {
        Form {
            Section {
                Picker("Player Engine", selection: $playerEngine) {
                    ForEach(PlayerEngineType.allCases) { engine in
                        Text(engine.label).tag(engine)
                    }
                }
                if playerEngine == .mpv {
                    Picker("Hardware Decoding", selection: $mpvHwdec) {
                        ForEach(MPVHardwareDecoding.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    Picker("Video Profile", selection: $mpvVideoProfile) {
                        ForEach(MPVVideoProfile.allCases) { prof in
                            Text(prof.label).tag(prof)
                        }
                    }
                    Toggle("Debanding Filter", isOn: $mpvDeband)
                    Stepper(
                        String(format: "Audio Delay: %+.2fs", mpvAudioDelay),
                        value: $mpvAudioDelay,
                        in: -2.0...2.0,
                        step: 0.05
                    )
                    Stepper(
                        String(format: "Subtitle Delay: %+.2fs", mpvSubtitleDelay),
                        value: $mpvSubtitleDelay,
                        in: -5.0...5.0,
                        step: 0.1
                    )
                    Toggle("Override ASS Subtitle Styles", isOn: $mpvOverrideAssStyles)
                }
            } header: {
                Text("mpv Engine (libmpv)")
            } footer: {
                Text("Uses native iOS libmpv (MPVKit + MoltenVK/Metal + libass) for MKV, HEVC, AV1, styled .ass subtitles, and custom headers.")
            }

            if playerEngine == .mpv {
                Section {
                    TextEditor(text: $mpvCustomConf)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 90)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Advanced mpv.conf")
                } footer: {
                    Text("One option per line (e.g. deband-iterations=2 or sub-scale=1.1). Lines starting with # are ignored.")
                }
            }

            Section("Playback & Controls") {
                Picker("Default Speed", selection: $defaultSpeed) {
                    Text("0.5x").tag(0.5)
                    Text("0.75x").tag(0.75)
                    Text("1.0x").tag(1.0)
                    Text("1.25x").tag(1.25)
                    Text("1.5x").tag(1.5)
                    Text("1.75x").tag(1.75)
                    Text("2.0x").tag(2.0)
                }

                Picker("Default Aspect Mode", selection: $aspectMode) {
                    ForEach(PlayerAspectMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Picker("Double-Tap Seek", selection: $doubleTapSeconds) {
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                }

                Stepper("Skip Intro: +\(skipSeconds)s", value: $skipSeconds, in: 15...180, step: 5)
                Toggle("Show Skip Intro Button", isOn: $showSkipIntro)
                Toggle("Auto-play Next Episode", isOn: $autoNext)
                Toggle("Keep Screen On", isOn: $playerKeepScreenOn)
            }

            Section("Gestures") {
                Toggle("Brightness & Volume Swipe", isOn: $brightnessVolumeGestures)
                Toggle("Horizontal Seek Swipe", isOn: $horizontalSeekGesture)
                Toggle("Long-Press 2.0x Speed Boost", isOn: $longPressBoost)
            }

            Section("Subtitles") {
                VStack(alignment: .leading) {
                    Text("Font Size: \(Int(subtitleSize)) pt")
                        .font(.subheadline)
                    Slider(value: $subtitleSize, in: 12...36, step: 1)
                        .tint(Theme.brand)
                }
                Picker("Text Color", selection: $subtitleColor) {
                    ForEach(SubtitleTextColor.allCases) { color in
                        Text(color.label).tag(color)
                    }
                }
                Toggle("Bold Text", isOn: $subtitleBold)
                Toggle("Drop Shadow", isOn: $subtitleShadow)
                VStack(alignment: .leading) {
                    Text("Background Opacity: \(Int(subtitleBgOpacity * 100))%")
                        .font(.subheadline)
                    Slider(value: $subtitleBgOpacity, in: 0...0.9, step: 0.05)
                        .tint(Theme.brand)
                }
            }
        }
        .navigationTitle("Player")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var readerSettingsPage: some View {
        Form {
            Section("Default Reading Mode") {
                Picker("Reading Mode", selection: $readingMode) {
                    ForEach(MangaReadingMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Section("Navigation & Zoom") {
                Picker("Tap Zones", selection: $tapZoneMode) {
                    ForEach(ReaderTapZoneMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Toggle("Invert Tap Zones", isOn: $invertTapZones)
                Toggle("Double-Tap to Zoom (Paged)", isOn: $doubleTapZoom)
            }

            Section("Display & Webtoon") {
                Picker("Background Color", selection: $readerBackground) {
                    ForEach(ReaderBackground.allCases) { bg in
                        Text(bg.label).tag(bg)
                    }
                }
                VStack(alignment: .leading) {
                    Text("Webtoon Side Padding: \(Int(webtoonPadding)) pt")
                        .font(.subheadline)
                    Slider(value: $webtoonPadding, in: 0...48, step: 4)
                        .tint(Theme.brand)
                }
                Toggle("Show Page Number", isOn: $showPageNumber)
                Toggle("Keep Screen On", isOn: $keepScreenOn)
            }

            Section("Color Filter & Night Dimmer") {
                Picker("Color Filter", selection: $colorFilter) {
                    ForEach(ReaderColorFilter.allCases) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
                VStack(alignment: .leading) {
                    Text("Custom Brightness Dimmer: \(Int(customDimmer * 100))%")
                        .font(.subheadline)
                    Slider(value: $customDimmer, in: 0...0.75, step: 0.05)
                        .tint(Theme.brand)
                }
            }
        }
        .navigationTitle("Reader")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var trackingSettingsPage: some View {
        Form {
            Section("AniList") {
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
            }

            Section("MyAnimeList") {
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
            }
        }
        .navigationTitle("Tracking")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var dataSettingsPage: some View {
        Form {
            Section("Backup & Restore") {
                Button {
                    let backup = BackupManager.createBackup(
                        library: library,
                        history: history,
                        repoStore: repoStore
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
        .navigationTitle("Data & Backup")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var aboutSettingsPage: some View {
        Form {
            Section {
                LabeledContent("Version", value: appVersion)
                LabeledContent("Extension Host", value: jvmHost.isRuntimeAvailable ? "OpenJDK Zero (-Xint)" : "Not linked")
                LabeledContent("Installed JARs", value: "\(jvmHost.installedExtensions.count)")
                LabeledContent("Saved Repos", value: "\(repoStore.repos.count)")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Helpers

    private func signedInRow(name: String, service: String) -> some View {
        HStack {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            VStack(alignment: .leading) {
                Text(name).font(.subheadline.weight(.semibold))
                Text("Connected to \(service)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func startAniListSignIn() {
        let url = tracking.authenticationURL
        isSigningIn = true
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: AniListTracker.callbackScheme) { callbackURL, error in
            isSigningIn = false
            authSession = nil
            if let error {
                presentAlert(title: "AniList Sign-In Failed", message: error.localizedDescription)
                return
            }
            guard let callbackURL else {
                presentAlert(title: "AniList Sign-In Failed", message: "No callback URL returned.")
                return
            }
            Task {
                do {
                    try await tracking.completeSignIn(callbackURL: callbackURL)
                } catch {
                    presentAlert(title: "AniList Sign-In Failed", message: error.localizedDescription)
                }
            }
        }
        session.presentationContextProvider = AuthPresentationShim.shared
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        session.start()
    }

    private func startMALSignIn() {
        isSigningInMAL = true
        Task {
            let url = await tracking.malAuthenticationURL()
            await MainActor.run {
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: MyAnimeListTracker.callbackScheme) { callbackURL, error in
                    isSigningInMAL = false
                    authSession = nil
                    if let error {
                        presentAlert(title: "MAL Sign-In Failed", message: error.localizedDescription)
                        return
                    }
                    guard let callbackURL else {
                        presentAlert(title: "MAL Sign-In Failed", message: "No callback URL returned.")
                        return
                    }
                    Task {
                        do {
                            try await tracking.completeMALSignIn(callbackURL: callbackURL)
                        } catch {
                            presentAlert(title: "MAL Sign-In Failed", message: error.localizedDescription)
                        }
                    }
                }
                session.presentationContextProvider = AuthPresentationShim.shared
                authSession = session
                session.start()
            }
        }
    }

    private func importFromAniList() {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let count = try await tracking.importLibrary(into: library)
                presentAlert(title: "Import Complete", message: "Synced \(count) anime entries from AniList.")
            } catch {
                presentAlert(title: "Import Failed", message: error.localizedDescription)
            }
        }
    }

    private func presentAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        showAlert = true
    }
}

#Preview {
    SettingsView()
        .environment(LibraryStore())
        .environment(TrackingStore())
        .environment(RepoStore())
        .environment(JVMExtensionHost())
        .environment(DownloadManager())
        .environment(HistoryStore())
}
