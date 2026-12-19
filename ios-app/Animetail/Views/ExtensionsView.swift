import SwiftUI

/// Android-style Extensions screen supporting:
/// 1) Installed on-device JS modules (Sora / Mangayomi)
/// 2) Extension Repositories (`index.min.json` Aniyomi/Tachiyomi repos & JS repos)
/// 3) Bridge Server (Suwayomi / Aniyomi `.apk` engine running on PC/VPS)
struct ExtensionsView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case installed = "Installed"
        case repos = "Repos"
        case bridge = "Bridge"
        var id: String { rawValue }
    }

    @Environment(ExtensionStore.self) private var extensions
    @Environment(RepoStore.self) private var repoStore
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(SuwayomiBridgeClient.self) private var bridge

    @State private var selectedTab: SectionTab = .installed
    @State private var manifestURLInput = ""
    @State private var repoURLInput = ""
    @State private var repoSearch = ""
    @State private var isInstalling = false
    @State private var installingEntryId: String?
    @State private var refreshingId: String?
    @State private var isTestingBridge = false
    @State private var alertTitle = "Extensions"
    @State private var alertMessage = ""
    @State private var showAlert = false

    private var filteredCatalog: [RepoExtensionEntry] {
        let q = repoSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return repoStore.catalog }
        return repoStore.catalog.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.language.localizedCaseInsensitiveContains(q)
                || ($0.pkgName?.localizedCaseInsensitiveContains(q) == true)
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

    // MARK: - Tab 1: Installed JS Extensions

    private var installedList: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: jvmHost.isRuntimeAvailable ? "cpu.fill" : "cpu")
                        .foregroundStyle(jvmHost.isRuntimeAvailable ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("On-Device JVM Host")
                            .font(.subheadline.weight(.semibold))
                        Text(jvmHost.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(jvmHost.installedExtensions) { ext in
                    ForEach(ext.sources) { source in
                        NavigationLink {
                            JVMExtensionBrowseView(source: source)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: source.kind == .anime ? "play.tv.fill" : "book.closed.fill")
                                    .foregroundStyle(Theme.brand)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.name)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(source.lang.uppercased()) · \(source.kind.label)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        jvmHost.removeExtension(jvmHost.installedExtensions[idx].pkgName)
                    }
                }
            } header: {
                Text("On-Device JAR Extensions (\(jvmHost.installedExtensions.count))")
            }

            Section {
                TextField("Module JSON URL", text: $manifestURLInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .disabled(isInstalling)

                Button {
                    installDirectModule()
                } label: {
                    if isInstalling {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Installing module…")
                        }
                    } else {
                        Label("Install Direct Module URL", systemImage: "plus.circle.fill")
                    }
                }
                .disabled(
                    isInstalling
                        || manifestURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            } header: {
                Text("Direct JS Module")
            } footer: {
                Text("Or switch to the Repos tab to add an Aniyomi/Tachiyomi index.min.json or Sora/Mangayomi JS repo URL.")
            }

            Section {
                if extensions.modules.isEmpty {
                    ContentUnavailableView {
                        Label("No JS extensions installed", systemImage: "puzzlepiece.extension")
                    } description: {
                        Text("Install from the Repos tab or paste a direct Sora module JSON URL above.")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(extensions.modules) { module in
                        moduleRow(module)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            extensions.remove(extensions.modules[index].id)
                        }
                    }
                }
            } header: {
                Text("Installed (\(extensions.modules.count))")
            }
        }
    }

    private func moduleRow(_ module: ExtensionModule) -> some View {
        let isActive = extensions.activeModule?.id == module.id

        return Button {
            extensions.activeModuleId = module.id
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: module.iconImageURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .foregroundStyle(Theme.brand)
                }
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(module.sourceName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if let version = module.version, !version.isEmpty {
                            Text("v\(version)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 6) {
                        if let language = module.language, !language.isEmpty { Text(language) }
                        if let type = module.type ?? module.streamType, !type.isEmpty { Text("· \(type)") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if refreshingId == module.id {
                    ProgressView()
                } else if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.brand)
                }
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                refreshModule(module)
            } label: {
                Label("Update", systemImage: "arrow.clockwise")
            }
            .tint(.blue)
        }
    }

    // MARK: - Tab 2: Repositories (Aniyomi `index.min.json` + JS Repos)

    private var reposList: some View {
        List {
            Section {
                TextField("Repo URL (index.min.json or JS repo)", text: $repoURLInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .disabled(isInstalling)

                Button {
                    addRepo()
                } label: {
                    if isInstalling {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading repository…")
                        }
                    } else {
                        Label("Add Repository URL", systemImage: "tray.and.arrow.down.fill")
                    }
                }
                .disabled(
                    isInstalling
                        || repoURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            } header: {
                Text("Add Repo (Aniyomi / Tachiyomi / JS)")
            } footer: {
                Text(
                    "Supports Sora/Mangayomi JS repos (install on-device) and Aniyomi/Tachiyomi index.min.json repos "
                        + "(install & run via your Bridge Server)."
                )
            }

            if !repoStore.repos.isEmpty {
                Section("Saved Repos (\(repoStore.repos.count))") {
                    ForEach(repoStore.repos) { repo in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(repo.name)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(repo.kind.badge)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(.quaternary))
                            }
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
                    TextField("Filter extensions…", text: $repoSearch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if repoStore.isRefreshing {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Refreshing repositories…")
                    }
                } else if filteredCatalog.isEmpty {
                    Text("Add a repository URL above to browse installable extensions.")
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
        let isInstalledJS = entry.kind == .jsRepo
            && extensions.modules.contains(where: {
                $0.manifestURL == (entry.manifestURL ?? entry.scriptURL)
            })
        let isInstalledJVM = entry.kind == .aniyomiRepo
            && entry.pkgName != nil
            && jvmHost.installedExtensions.contains(where: { $0.pkgName == entry.pkgName })

        return HStack(spacing: 10) {
            AsyncImage(url: entry.iconURL) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: entry.kind == .jsRepo ? "puzzlepiece.extension" : "shippingbox")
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
                    Text("· \(entry.kind.badge)")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if installingEntryId == entry.id {
                ProgressView()
            } else if isInstalledJS || isInstalledJVM {
                Text("Installed")
                    .font(.caption)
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

    // MARK: - Tab 3: Bridge Server (Suwayomi / Aniyomi APK Engine)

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
                        Label("Connect & Load APK Sources", systemImage: "server.rack")
                    }
                }
                .disabled(!bridge.isConfigured || isTestingBridge)

                if let status = bridge.lastStatusMessage {
                    Label(status, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            } header: {
                Text("Suwayomi / Aniyomi Bridge Server")
            } footer: {
                Text(
                    "iOS cannot execute Android .apk bytecode natively. Point AniTail at a self-hosted "
                        + "Suwayomi-Server on your PC or VPS to install and browse Tachiyomi/Aniyomi .apk extensions directly here."
                )
            }

            if !bridge.sources.isEmpty {
                Section("Connected APK Sources (\(bridge.sources.count))") {
                    ForEach(bridge.sources) { source in
                        NavigationLink {
                            BridgeSourceBrowseView(source: source)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.name)
                                        .font(.subheadline.weight(.medium))
                                    Text(source.lang.uppercased())
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func installDirectModule() {
        let url = manifestURLInput
        isInstalling = true
        Task {
            defer { isInstalling = false }
            do {
                _ = try await extensions.install(manifestURLString: url)
                manifestURLInput = ""
            } catch {
                presentAlert(title: "Install Failed", message: error.localizedDescription)
            }
        }
    }

    private func addRepo() {
        let url = repoURLInput
        isInstalling = true
        Task {
            defer { isInstalling = false }
            do {
                let repo = try await repoStore.addRepo(urlString: url)
                repoURLInput = ""
                presentAlert(
                    title: "Repository Added",
                    message: "Loaded \(repo.name). Browse and install extensions below."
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
                switch entry.kind {
                case .jsRepo:
                    _ = try await extensions.installFromRepoEntry(entry)
                case .aniyomiRepo:
                    if jvmHost.isRuntimeAvailable {
                        let installed = try await jvmHost.installFromRepoEntry(entry)
                        presentAlert(
                            title: "Installed On-Device",
                            message: "Converted \(installed.name) (.apk → .jar) with \(installed.sources.count) source(s). Open it from the Installed tab."
                        )
                    } else if bridge.isConfigured, let pkg = entry.pkgName {
                        try await bridge.installExtension(pkgName: pkg)
                        presentAlert(
                            title: "APK Installed on Bridge",
                            message: "\(entry.name) was installed on your Bridge Server and is ready under the Bridge tab."
                        )
                    } else {
                        selectedTab = .bridge
                        presentAlert(
                            title: "OpenJDK Runtime Not Bundled",
                            message: "This build doesn't include the cached OpenJDK iOS runtime yet. Run the OpenJDK iOS CI workflow to enable on-device .apk → .jar execution, or configure your Suwayomi Bridge URL as a fallback."
                        )
                    }
                }
            } catch {
                presentAlert(title: "Install Failed", message: error.localizedDescription)
            }
        }
    }

    private func refreshModule(_ module: ExtensionModule) {
        refreshingId = module.id
        Task {
            defer { refreshingId = nil }
            do {
                try await extensions.refresh(module)
            } catch {
                presentAlert(title: "Update Failed", message: error.localizedDescription)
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
            .environment(ExtensionStore())
            .environment(RepoStore())
            .environment(JVMExtensionHost())
            .environment(SuwayomiBridgeClient())
    }
}
