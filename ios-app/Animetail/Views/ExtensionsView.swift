import SwiftUI

/// Manage third-party Sora-compatible JavaScript extension modules.
///
/// Mirrors Dartotsu's extension-bridge model: Animetail does not host or bundle
/// any streaming sources or media. Users can add their own module manifest URLs
/// here and switch which source is active.
struct ExtensionsView: View {
    @Environment(ExtensionStore.self) private var extensions

    @State private var manifestURLInput = ""
    @State private var isInstalling = false
    @State private var refreshingId: String?
    @State private var errorMessage: String?
    @State private var showError = false

    var body: some View {
        List {
            installSection
            installedSection
            disclaimerSection
        }
        .navigationTitle("Extensions")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Extension Error", isPresented: $showError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage ?? "Something went wrong.")
        }
    }

    private var installSection: some View {
        Section {
            TextField("https://example.com/module.json", text: $manifestURLInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .disabled(isInstalling)

            Button {
                installModule()
            } label: {
                if isInstalling {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Installing module…")
                    }
                } else {
                    Label("Add Module", systemImage: "plus.circle.fill")
                }
            }
            .disabled(
                isInstalling
                    || manifestURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        } header: {
            Text("Install Sora-compatible JS module")
        } footer: {
            Text(
                "Paste a direct URL to a Sora-format module manifest JSON. "
                    + "The script runs locally inside iOS JavaScriptCore."
            )
        }
    }

    private var installedSection: some View {
        Section {
            if extensions.modules.isEmpty {
                ContentUnavailableView {
                    Label("No extensions installed", systemImage: "puzzlepiece.extension")
                } description: {
                    Text("Add a Sora-compatible module URL above to load episodes and play streams in-app.")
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
        } footer: {
            if !extensions.modules.isEmpty {
                Text("Tap a module to make it your active source. Swipe left to remove.")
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
                    image
                        .resizable()
                        .scaledToFill()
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
                        if let language = module.language, !language.isEmpty {
                            Text(language)
                        }
                        if let streamType = module.streamType, !streamType.isEmpty {
                            Text("· \(streamType)")
                        }
                        if let author = module.authorName, !author.isEmpty {
                            Text("· \(author)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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

    private var disclaimerSection: some View {
        Section {
            Text(
                "Animetail is a tracking and library client. It does not host, provide, or maintain "
                    + "streaming content or third-party extensions. Users are responsible for any "
                    + "external modules they choose to install."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        } header: {
            Text("Notice")
        }
    }

    private func installModule() {
        let url = manifestURLInput
        isInstalling = true
        Task {
            defer { isInstalling = false }
            do {
                _ = try await extensions.install(manifestURLString: url)
                manifestURLInput = ""
            } catch {
                errorMessage = error.localizedDescription
                showError = true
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
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }
}

#Preview {
    NavigationStack {
        ExtensionsView()
            .environment(ExtensionStore())
    }
}
