import SwiftUI

struct RootView: View {
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.system

    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("Library", systemImage: "books.vertical.fill") }

            HomeView()
                .tabItem { Label("Discover", systemImage: "sparkles.tv.fill") }

            MangaView()
                .tabItem { Label("Manga", systemImage: "book.fill") }

            SearchView()
                .tabItem { Label("Browse", systemImage: "safari.fill") }

            SettingsView()
                .tabItem { Label("More", systemImage: "ellipsis.circle.fill") }
        }
        .preferredColorScheme(appearanceMode.colorScheme)
    }
}

#Preview {
    RootView()
        .environment(LibraryStore())
        .environment(MangaLibraryStore())
        .environment(TrackingStore())
        .environment(RepoStore())
        .environment(JVMExtensionHost())
        .environment(SuwayomiBridgeClient())
        .environment(DownloadManager())
        .environment(HistoryStore())
}
