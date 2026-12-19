import SwiftUI

struct RootView: View {
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.system

    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Home", systemImage: "house.fill") }

            MangaView()
                .tabItem { Label("Manga", systemImage: "book.fill") }

            SearchView()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }

            LibraryView()
                .tabItem { Label("Library", systemImage: "books.vertical.fill") }

            DownloadsView()
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle.fill") }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
        .preferredColorScheme(appearanceMode.colorScheme)
    }
}

#Preview {
    RootView()
        .environment(LibraryStore())
        .environment(MangaLibraryStore())
        .environment(TrackingStore())
        .environment(ExtensionStore())
        .environment(RepoStore())
        .environment(JVMExtensionHost())
        .environment(SuwayomiBridgeClient())
        .environment(DownloadManager())
        .environment(HistoryStore())
}
