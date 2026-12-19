import SwiftUI

@main
struct AnimetailApp: App {
    @State private var library = LibraryStore()
    @State private var mangaLibrary = MangaLibraryStore()
    @State private var tracking = TrackingStore()
    @State private var extensions = ExtensionStore()
    @State private var downloads = DownloadManager()
    @State private var history = HistoryStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(mangaLibrary)
                .environment(tracking)
                .environment(extensions)
                .environment(downloads)
                .environment(history)
                .tint(Theme.brand)
                .task {
                    if tracking.isSignedIn || tracking.isMALSignedIn {
                        await tracking.refreshUsername()
                    }
                }
        }
    }
}
