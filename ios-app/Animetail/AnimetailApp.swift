import SwiftUI

@main
struct AnimetailApp: App {
    @State private var library = LibraryStore()
    @State private var mangaLibrary = MangaLibraryStore()
    @State private var tracking = TrackingStore()
    @State private var extensions = ExtensionStore()
    @State private var repoStore = RepoStore()
    @State private var jvmHost = JVMExtensionHost()
    @State private var bridge = SuwayomiBridgeClient()
    @State private var downloads = DownloadManager()
    @State private var history = HistoryStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(mangaLibrary)
                .environment(tracking)
                .environment(extensions)
                .environment(repoStore)
                .environment(jvmHost)
                .environment(bridge)
                .environment(downloads)
                .environment(history)
                .tint(Theme.brand)
                .task {
                    if tracking.isSignedIn || tracking.isMALSignedIn {
                        await tracking.refreshUsername()
                    }
                    if jvmHost.isRuntimeAvailable && !jvmHost.installedExtensions.isEmpty {
                        try? await jvmHost.ensureStarted()
                    }
                    if bridge.isConfigured {
                        try? await bridge.testConnectionAndLoadSources()
                    }
                }
        }
    }
}
