import SwiftUI

/// Bottom navigation matching Android Animetail's HomeScreen. Built with the
/// iOS 26 SDK, the system TabView renders as a Liquid Glass tab bar.
struct RootView: View {
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.system
    @AppStorage(MoreKeys.navStyle) private var navStyle = NavStyle.moveHistoryToMore
    @State private var selection: TopLevelTab = .animeLibrary
    @State private var cloudflareSolver = CloudflareSolver.shared

    var body: some View {
        TabView(selection: $selection) {
            ForEach(navStyle.tabs) { tab in
                TopLevelTabContent(tab: tab)
                    .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                    .tag(tab)
            }
        }
        .modifier(GlassTabBarBehavior())
        .onChange(of: navStyle) { _, style in
            if !style.tabs.contains(selection) { selection = .more }
        }
        .preferredColorScheme(appearanceMode.colorScheme)
        .sheet(item: $cloudflareSolver.activeRequest) { request in
            CloudflareWebViewSheet(
                url: request.url,
                userAgent: request.userAgent,
                isAutomaticChallenge: true,
                title: request.url.host ?? "Cloudflare Verification"
            ) { ok, ua, cookies in
                cloudflareSolver.finishActiveRequest(
                    request: request,
                    ok: ok,
                    userAgent: ua,
                    cookies: cookies
                )
            }
        }
    }
}

/// Root content for a tab. Views that don't own a NavigationStack get one here.
struct TopLevelTabContent: View {
    let tab: TopLevelTab

    var body: some View {
        switch tab {
        case .animeLibrary: LibraryView()
        case .mangaLibrary: MangaView()
        case .browse: BrowseView()
        case .more: MoreView()
        case .updates: NavigationStack { UpdatesView() }
        case .history:
            NavigationStack {
                HistoryView()
                    .navigationTitle("History")
            }
        }
    }
}

/// iOS 26: collapse the glass tab bar while scrolling, like Android hides its bar.
private struct GlassTabBarBehavior: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#Preview {
    RootView()
        .environment(LibraryStore())
        .environment(MangaLibraryStore())
        .environment(TrackingStore())
        .environment(RepoStore())
        .environment(JVMExtensionHost())
        .environment(DownloadManager())
        .environment(HistoryStore())
}
