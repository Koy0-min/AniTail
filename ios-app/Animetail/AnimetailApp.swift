import SwiftUI

@main
struct AnimetailApp: App {
    @State private var library = LibraryStore()
    @State private var mangaLibrary = MangaLibraryStore()
    @State private var tracking = TrackingStore()
    @State private var repoStore = RepoStore()
    @State private var jvmHost = JVMExtensionHost()
    @State private var downloads = DownloadManager()
    @State private var history = HistoryStore()

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let jvmLogURL = docs.appendingPathComponent("jvm.log")
        _ = anitail_jvm_redirect_stdio(jvmLogURL.path)
        AppLogger.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(mangaLibrary)
                .environment(tracking)
                .environment(repoStore)
                .environment(jvmHost)
                .environment(downloads)
                .environment(history)
                .tint(Theme.brand)
                .task {
                    if tracking.isSignedIn || tracking.isMALSignedIn {
                        await tracking.refreshUsername()
                    }
                    if jvmHost.isRuntimeAvailable && !jvmHost.installedExtensions.isEmpty {
                        AppLogger.shared.info("Auto-starting JVM host for \(jvmHost.installedExtensions.count) installed extension(s)", category: "JVM")
                        do {
                            try await jvmHost.ensureStarted()
                        } catch {
                            AppLogger.shared.error("JVM auto-start failed: \(error.localizedDescription)", category: "JVM")
                        }
                    }
                }
        }
    }
}
