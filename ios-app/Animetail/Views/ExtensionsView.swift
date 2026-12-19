import SwiftUI

/// Android Aniyomi / Animetail-style Extensions screen:
/// 1) Installed on-device `.jar` extensions (Aniyomi anime + Tachiyomi manga)
/// 2) Extension Repositories (`index.min.json` Aniyomi/Tachiyomi repos -> `.apk` to `.jar` on-device)
/// 3) Optional Suwayomi Bridge Server fallback
struct ExtensionsView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case installed = "Installed"
        case repos = "Repos"
        case bridge = "Bridge"
        var id: String { rawValue }
    }

    enum MediaFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case anime = "Anime"
        case manga = "Manga"
        var id: String { rawValue }
    }

    @Environment(RepoStore.self) private var repoStore
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(SuwayomiBridgeClient.self) private var bridge

    @State private var selectedTab: SectionTab = .installed
    @State private var mediaFilter: MediaFilter = .all
    @State private var repoURLInput = ""
    @State private var repoSearch = ""
    @State private var isAddingRepo = false
    @State private var installingEntryId: String?
    @State private var isTestingBridge = false
    @State private var alertTitle = "Extensions"
    @State private var alertMessage = ""
    @State private var showAlert = false

    @AppStorage("showNSFWExtensions") private var showNSFW = false

    private var filteredCatalog: [RepoExtensionEntry] {
        let q = repoSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return repoStore.catalog.filter { entry in
            if !showNSFW && entry.isNSFW { return false }
            switch mediaFilter {
            case .all: break
            case .anime: if !entry.isAnime { return false }
            case .manga: if entry.isAnime { return false }
            }
            guard !q.isEmpty else { return true }
            return entry.name.localizedCaseInsensitiveContains(q)
                || entry.language.localizedCaseInsensitiveContains(q)
                || (entry.pkgName?.localizedCaseInsensitiveContains(q) == true)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Tab", selection: $selectedTab) {
                ForEach(SectionTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            switch selectedTab {
            case .installed:
                installedList
            case .repos:
                reposList
            case .bridge:
                bridgeList
            }
        }
        .navigationTitle("Extensions")
        .navigationBarTitleDisplayMode(.inline)
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
        .task {
            if !repoStore.repos.isEmpty && repoStore.catalog.isEmpty {
                await repoStore.refreshAll()
            }
        }
    }

    // MARK: - Tab 1: Installed On-Device JAR Extensions

    private var installedList: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: jvmHost.isRuntimeAvailable ? "cpu.fill" : "cpu")
                        .font(.title3)
                        .foregroundStyle(jvmHost.isRuntimeAvailable ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("On-Device JVM Runtime")
                            .font(.subheadline.weight(.semibold))
                        Text(jvmHost.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !jvmHost.allAnimeSources.isEmpty {
                Section("Anime Extensions (\(jvmHost.allAnimeSources.count))") {
                    ForEach(jvmHost.allAnimeSources) { source in
                        NavigationLink {
                            JVMExtensionBrowseView(source: source)
                        } label: {
                            sourceRow(source)
                        }
                    }
                }
            }

            if !jvmHost.allMangaSources.isEmpty {
                Section("Manga Extensions (\(jvmHost.allMangaSources.count))") {
                    ForEach(jvmHost.allMangaSources) { source in
                        NavigationLink {
                            JVMExtensionBrowseView(source: source)
                        } label: {
                            sourceRow(source)
                        }
                    }
                }
            }

            Section {
                if jvmHost.installedExtensions.isEmpty {
                    ContentUnavailableView {
                        Label("No extensions installed", systemImage: "puzzlepiece.extension")
                    } description: {
                        Text("Switch to the Repos tab to add an Aniyomi (anime) or Tachiyomi (manga) index.min.json repository.")
                    } actions: {
                        Button("Add Repo") { selectedTab = .repos }
                            .buttonStyle(.borderedProminent)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(jvmHost.installedExtensions) { ext in
                        HStack(spacing: 10) {
                            AsyncImage(url: ext.iconURL.flatMap { URL(string: $0) }) { img in
                                img.resizable().scaledToFill()
                            } placeholder: {
                                Image(systemName: ext.kind == .anime ? "play.tv.fill" : "book.closed.fill")
                                    .foregroundStyle(Theme.brand)
                            }
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 7))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(ext.name)
                                    .font(.subheadline.weight(.medium))
                                Text("\(ext.language.uppercased()) · v\(ext.version) · \(ext.kind.label)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            jvmHost.removeExtension(jvmHost.installedExtensions[idx].pkgName)
                        }
                    }
                }
            } header: {
                Text("Installed Packages (\(jvmHost.installedExtensions.count))")
            }
        }
    }

    private func sourceRow(_ source: JVMSourceDescriptor) -> some View {
        HStack(spacing: 10) {
            Image(systemName: source.kind == .anime ? "play.tv.fill" : "book.closed.fill")
                .foregroundStyle(Theme.brand)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name)
                    .font(.subheadline.weight(.medium))
                Text("\(source.lang.uppercased()) · \(source.kind.label)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Tab 2: Aniyomi / Tachiyomi `index.min.json` Repos

    private var reposList: some View {
        List {
            Section {
                TextField("Repo URL (index.min.json)", text: $repoURLInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .disabled(isAddingRepo)

                Button {
                    addRepo()
                } label: {
                    if isAddingRepo {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading repository…")
                        }
                    } else {
                        Label("Add Extension Repo", systemImage: "tray.and.arrow.down.fill")
                    }
                }
                .disabled(
                    isAddingRepo
                        || repoURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            } header: {
                Text("Add Aniyomi / Tachiyomi Repo")
            } footer: {
                Text("Paste any Aniyomi (anime) or Tachiyomi/Mihon (manga) index.min.json URL. Tapping Install converts the .apk to a .jar plugin on-device.")
            }

            if !repoStore.repos.isEmpty {
                Section("Saved Repos (\(repoStore.repos.count))") {
                    ForEach(repoStore.repos) { repo in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(repo.name)
                                .font(.subheadline.weight(.semibold))
                            Text(repo.url)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            repoStore.removeRepo(repoStore.repos[idx].id)
                        }
                    }
                }
            }

            Section {
                if !repoStore.catalog.isEmpty {
                    Picker("Type", selection: $mediaFilter) {
                        ForEach(MediaFilter.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)

                    TextField("Search extensions…", text: $repoSearch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if repoStore.isRefreshing {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Refreshing repositories…")
                    }
                } else if filteredCatalog.isEmpty {
                    Text("Add an Aniyomi or Tachiyomi repo URL above to browse installable extensions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredCatalog.prefix(150)) { entry in
                        repoEntryRow(entry)
                    }
                }
            } header: {
                HStack {
                    Text("Available Extensions (\(filteredCatalog.count))")
                    Spacer()
                    if !repoStore.repos.isEmpty {
                        Button("Refresh") {
                            Task { await repoStore.refreshAll() }
                        }
                        .font(.caption)
                    }
                }
            }
        }
    }

    private func repoEntryRow(_ entry: RepoExtensionEntry) -> some View {
        let isInstalled = entry.pkgName != nil
            && jvmHost.installedExtensions.contains(where: { $0.pkgName == entry.pkgName })

        return HStack(spacing: 10) {
            AsyncImage(url: entry.iconURL) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: entry.isAnime ? "play.tv" : "book.closed")
                    .foregroundStyle(Theme.brand)
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(entry.language.uppercased())
                    Text("v\(entry.version)")
                    Text(entry.isAnime ? "· Anime" : "· Manga")
                        .foregroundStyle(entry.isAnime ? Theme.brand : .secondary)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if installingEntryId == entry.id {
                ProgressView()
            } else if isInstalled {
                Text("Installed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                Button("Install") {
                    installRepoEntry(entry)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Tab 3: Suwayomi Bridge Fallback

    private var bridgeList: some View {
        @Bindable var bindableBridge = bridge
        return List {
            Section {
                TextField("Bridge Server URL (host:4567)", text: $bindableBridge.serverURLString)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                Button {
                    testBridge()
                } label: {
                    if isTestingBridge {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Connecting…")
                        }
                    } else {
                        Label("Connect & Load Bridge Sources", systemImage: "server.rack")
                    }
                }
                .disabled(!bridge.isConfigured || isTestingBridge)

                if let status = bridge.lastStatusMessage {
                    Label(status, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            } header: {
                Text("Optional Suwayomi Bridge Fallback")
            } footer: {
                Text("Optional fallback if you want to offload heavy extensions to a self-hosted Suwayomi server on your PC or VPS.")
            }

            if !bridge.sources.isEmpty {
                Section("Bridge Sources (\(bridge.sources.count))") {
                    ForEach(bridge.sources) { source in
                        NavigationLink {
                            BridgeSourceBrowseView(source: source)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name)
                                    .font(.subheadline.weight(.medium))
                                Text(source.lang.uppercased())
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func addRepo() {
        let url = repoURLInput
        isAddingRepo = true
        Task {
            defer { isAddingRepo = false }
            do {
                let repo = try await repoStore.addRepo(urlString: url)
                repoURLInput = ""
                presentAlert(
                    title: "Repository Added",
                    message: "Loaded \(repo.name). Tap Install on any extension below to convert it to a .jar on-device."
                )
            } catch {
                presentAlert(title: "Repo Error", message: error.localizedDescription)
            }
        }
    }

    private func installRepoEntry(_ entry: RepoExtensionEntry) {
        installingEntryId = entry.id
        Task {
            defer { installingEntryId = nil }
            do {
                if jvmHost.isRuntimeAvailable {
                    let installed = try await jvmHost.installFromRepoEntry(entry)
                    presentAlert(
                        title: "Installed On-Device",
                        message: "Converted \(installed.name) (.apk → .jar) with \(installed.sources.count) source(s). Open it from the Installed tab."
                    )
                } else if bridge.isConfigured, let pkg = entry.pkgName {
                    try await bridge.installExtension(pkgName: pkg)
                    presentAlert(
                        title: "Installed on Bridge",
                        message: "\(entry.name) was installed on your Suwayomi Bridge server."
                    )
                } else {
                    presentAlert(
                        title: "OpenJDK Runtime Not Bundled",
                        message: "Run the Build OpenJDK iOS Runtime workflow once so on-device .apk → .jar execution is bundled in your IPA, or set a Suwayomi Bridge URL in the Bridge tab."
                    )
                }
            } catch {
                presentAlert(title: "Install Failed", message: error.localizedDescription)
            }
        }
    }

    private func testBridge() {
        isTestingBridge = true
        Task {
            defer { isTestingBridge = false }
            do {
                try await bridge.testConnectionAndLoadSources()
            } catch {
                presentAlert(title: "Bridge Connection Failed", message: error.localizedDescription)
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
    NavigationStack {
        ExtensionsView()
            .environment(RepoStore())
            .environment(JVMExtensionHost())
            .environment(SuwayomiBridgeClient())
    }
}
