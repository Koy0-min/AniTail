import SwiftUI

/// Port of Android `MoreScreen` (eu.kanade.presentation.more.MoreScreen).
struct MoreView: View {
    @Environment(DownloadManager.self) private var downloads
    @AppStorage(MoreKeys.navStyle) private var navStyle = NavStyle.moveHistoryToMore
    @AppStorage(MoreKeys.downloadedOnly) private var downloadedOnly = false
    @AppStorage(MoreKeys.incognito) private var incognito = false
    @State private var presentedTab: TopLevelTab?
    @State private var showNetworkStream = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section { LogoHeader() }
                    .listRowBackground(Color.clear)

                Section {
                    Toggle(isOn: $downloadedOnly) {
                        MoreRow(title: "Downloaded only", subtitle: "Filters all entries in your library", icon: "icloud.slash")
                    }
                    Toggle(isOn: $incognito) {
                        MoreRow(title: "Incognito mode", subtitle: "Pauses your history", icon: "eyeglasses")
                    }
                }

                Section {
                    movedTabRow
                    NavigationLink { DownloadsView() } label: {
                        MoreRow(title: "Download queue", subtitle: downloadQueueSummary, icon: "arrow.down.circle")
                    }
                    NavigationLink { StatsView() } label: {
                        MoreRow(title: "Statistics", icon: "chart.bar")
                    }
                    Button { showNetworkStream = true } label: {
                        MoreRow(title: "Network stream", subtitle: "Play a direct link inside the built-in player", icon: "link")
                    }
                    .tint(.primary)
                    NavigationLink { SettingsView(page: .data) } label: {
                        MoreRow(title: "Data and storage", icon: "externaldrive")
                    }
                }

                Section {
                    NavigationLink { SettingsView() } label: {
                        MoreRow(title: "Settings", icon: "gearshape")
                    }
                    NavigationLink { SettingsView(page: .player) } label: {
                        MoreRow(title: "Player settings", icon: "play.rectangle")
                    }
                    NavigationLink { SettingsView(page: .about) } label: {
                        MoreRow(title: "About", icon: "info.circle")
                    }
                    NavigationLink { LogsView() } label: {
                        MoreRow(title: "Logs", subtitle: "App & JVM diagnostic logs", icon: "doc.text.magnifyingglass")
                    }
                    Button {
                        if let url = URL(string: "https://aniyomi.org/docs/guides/troubleshooting/") { openURL(url) }
                    } label: {
                        MoreRow(title: "Help", icon: "questionmark.circle")
                    }
                    .tint(.primary)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $presentedTab) { tab in
                TopLevelTabContent(tab: tab)
            }
            .sheet(isPresented: $showNetworkStream) {
                NetworkStreamSheet()
            }
        }
    }
}

extension MoreView {
    /// The tab Android's NavStyle moved off the bottom bar.
    @ViewBuilder
    private var movedTabRow: some View {
        let tab = navStyle.moreTab
        switch tab {
        case .history, .updates:
            NavigationLink {
                if tab == .history {
                    HistoryView().navigationTitle("History")
                } else {
                    UpdatesView()
                }
            } label: {
                MoreRow(title: tab.title, icon: tab.systemImage)
            }
        default:
            // These roots own a NavigationStack, so present instead of pushing.
            Button { presentedTab = tab } label: {
                MoreRow(title: tab.title, icon: tab.systemImage)
            }
            .tint(.primary)
        }
    }

    private var downloadQueueSummary: String? {
        let pending = downloads.items.filter { $0.state == .queued || $0.state == .downloading }.count
        guard pending > 0 else { return nil }
        return "\(pending) remaining"
    }
}

/// Android `TextPreferenceWidget`-style row: icon, title, optional subtitle.
struct MoreRow: View {
    let title: String
    var subtitle: String? = nil
    let icon: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(Theme.brand)
        }
    }
}

/// Android `LogoHeader`: centered app logo.
struct LogoHeader: View {
    var body: some View {
        HStack {
            Spacer()
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel("Animetail")
            Spacer()
        }
        .padding(.vertical, 20)
    }
}
