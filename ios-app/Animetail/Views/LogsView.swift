import SwiftUI
import UIKit

/// In-app JVM & App diagnostic log viewer + 4-step Boot Self-Test (Settings / More → Logs).
struct LogsView: View {
    @Environment(JVMExtensionHost.self) private var jvmHost
    @Environment(RepoStore.self) private var repoStore
    private let logger = AppLogger.shared

    enum LogTab: String, CaseIterable, Identifiable {
        case jvm = "JVM Log"
        case app = "App Log"
        var id: String { rawValue }
    }

    enum StepStatus: Equatable {
        case idle
        case running
        case passed(String)
        case failed(String)
    }

    struct SelfTestStep: Identifiable {
        let id: String
        let title: String
        var status: StepStatus = .idle
    }

    @State private var activeTab: LogTab = .jvm
    @State private var jvmLogText: String = ""
    @State private var searchText = ""
    @State private var selectedLevel: LogLevel? = nil
    @State private var showDiagnostics = false
    @State private var showCrashSheet = false
    @State private var showClearConfirm = false
    @State private var copiedToast = false

    @State private var isRunningSelfTest = false
    @State private var selfTestSteps: [SelfTestStep] = [
        SelfTestStep(id: "a", title: "a. Start VM & read java.version"),
        SelfTestStep(id: "b", title: "b. Load host JAR & call selfTestPing()"),
        SelfTestStep(id: "c", title: "c. Convert one small APK to JAR"),
        SelfTestStep(id: "d", title: "d. Load extension JAR & list sources"),
    ]

    private var filteredEntries: [LogEntry] {
        logger.entries.reversed().filter { entry in
            if let selectedLevel, entry.level != selectedLevel {
                return false
            }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                return entry.message.lowercased().contains(q)
                    || entry.category.lowercased().contains(q)
                    || entry.level.rawValue.lowercased().contains(q)
            }
            return true
        }
    }

    private var filteredJVMLogLines: [String] {
        let lines = jvmLogText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !searchText.isEmpty else { return lines }
        let q = searchText.lowercased()
        return lines.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        List {
            if let crash = logger.lastCrashReport {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Previous Crash Report Captured", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                        Text(crash.split(separator: "\n").prefix(4).joined(separator: "\n"))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                        HStack(spacing: 12) {
                            Button("Inspect Crash") {
                                showCrashSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.small)

                            Button("Dismiss", role: .destructive) {
                                logger.clearCrashReports()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Button {
                    Task { await runBootSelfTest() }
                } label: {
                    HStack {
                        if isRunningSelfTest {
                            ProgressView()
                                .controlSize(.small)
                            Text("Running Boot Self-Test…")
                        } else {
                            Label("Run Boot Self-Test (a → d)", systemImage: "play.circle.fill")
                        }
                    }
                }
                .disabled(isRunningSelfTest)

                ForEach(selfTestSteps) { step in
                    HStack(alignment: .top, spacing: 10) {
                        stepIcon(step.status)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.title)
                                .font(.subheadline.weight(.medium))
                            if let detail = stepDetail(step.status) {
                                Text(detail)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(stepDetailColor(step.status))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("JVM Boot Self-Test")
            } footer: {
                Text("Runs on the dedicated 24 MB stack pthread. The first step that fails or aborts pinpoints the exact cause (check Documents/jvm.log after a crash).")
            }

            Section {
                DisclosureGroup("Environment & Runtime Diagnostics", isExpanded: $showDiagnostics) {
                    diagnosticsRows
                }
            }

            Section {
                Picker("Log Source", selection: $activeTab) {
                    ForEach(LogTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))

                if activeTab == .app {
                    Picker("Filter Level", selection: $selectedLevel) {
                        Text("All (\(logger.entries.count))").tag(LogLevel?.none)
                        ForEach(LogLevel.allCases) { level in
                            Text(level.label).tag(LogLevel?.some(level))
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 6, trailing: 12))
                }
            }

            if activeTab == .jvm {
                Section {
                    if jvmLogText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView(
                            "JVM Log Empty",
                            systemImage: "terminal",
                            description: Text("Run the Boot Self-Test or install an extension to capture stdout/stderr in Documents/jvm.log.")
                        )
                    } else {
                        Text(filteredJVMLogLines.suffix(400).joined(separator: "\n"))
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } header: {
                    HStack {
                        Text("Documents/jvm.log")
                        Spacer()
                        Button("Refresh") { reloadJVMLog() }
                            .font(.caption)
                    }
                }
            } else {
                Section("App Log Entries (\(filteredEntries.count))") {
                    if filteredEntries.isEmpty {
                        ContentUnavailableView(
                            "No Log Entries",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text(searchText.isEmpty ? "Events and errors will appear here as you use the app." : "No logs match \"\(searchText)\".")
                        )
                    } else {
                        ForEach(filteredEntries) { entry in
                            LogEntryRow(entry: entry)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    UIPasteboard.general.string = entry.formattedLine
                                    triggerCopiedToast()
                                }
                        }
                    }
                }
            }
        }
        .navigationTitle("JVM & App Logs")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Filter logs")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    reloadJVMLog()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh Logs")

                Button {
                    UIPasteboard.general.string = logger.fullExportText(jvmStatus: jvmHost.statusMessage)
                    triggerCopiedToast()
                } label: {
                    Image(systemName: copiedToast ? "checkmark" : "doc.on.doc")
                }
                .accessibilityLabel("Copy All Logs")

                ShareLink(
                    item: logger.fullExportText(jvmStatus: jvmHost.statusMessage),
                    subject: Text("AniTail iOS JVM & App Logs")
                ) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share Logs")

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Clear Logs")
            }
        }
        .confirmationDialog("Clear all captured logs?", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("Clear App & JVM Logs", role: .destructive) {
                logger.clearLogs()
                logger.clearJVMLog()
                jvmLogText = ""
            }
        }
        .sheet(isPresented: $showCrashSheet) {
            NavigationStack {
                ScrollView {
                    Text(logger.lastCrashReport ?? "")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle("Last Crash Report")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Close") { showCrashSheet = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: logger.lastCrashReport ?? "") {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .onAppear {
            logger.refreshCrashReports()
            reloadJVMLog()
        }
    }

    // MARK: - Boot Self-Test Runner

    @MainActor
    private func runBootSelfTest() async {
        isRunningSelfTest = true
        defer {
            isRunningSelfTest = false
            reloadJVMLog()
        }

        for idx in selfTestSteps.indices {
            selfTestSteps[idx].status = .idle
        }

        // Step (a): Start VM & print System.getProperty("java.version")
        selfTestSteps[0].status = .running
        do {
            let version = try await jvmHost.selfTestStepA_StartAndJavaVersion()
            selfTestSteps[0].status = .passed("java.version = \(version)")
            reloadJVMLog()
        } catch {
            selfTestSteps[0].status = .failed(error.localizedDescription)
            return
        }

        // Step (b): Load AniTailExtensionHost from anitail-extension-host.jar & call selfTestPing() -> "ok"
        selfTestSteps[1].status = .running
        do {
            let ping = try await jvmHost.selfTestStepB_HostClassPing()
            if ping == "ok" {
                selfTestSteps[1].status = .passed("selfTestPing() -> \"ok\"")
            } else {
                selfTestSteps[1].status = .failed("Unexpected return value: \"\(ping)\"")
                return
            }
            reloadJVMLog()
        } catch {
            selfTestSteps[1].status = .failed(error.localizedDescription)
            return
        }

        // Step (c): Convert one small APK to a JAR
        selfTestSteps[2].status = .running
        if repoStore.catalog.isEmpty && !repoStore.repos.isEmpty {
            await repoStore.refreshAll()
        }
        guard let candidate = repoStore.catalog.first(where: {
            ($0.pkgName?.isEmpty == false) && ($0.apkName?.isEmpty == false)
        }) else {
            selfTestSteps[2].status = .failed("Add an extension repo in Browse → Extensions first so Step (c) can download a small APK.")
            return
        }

        let converted: (jarPath: String, pkgName: String, apkBytes: Int, jarBytes: Int)
        do {
            converted = try await jvmHost.selfTestStepC_ConvertSmallApk(entry: candidate)
            let apkKB = max(1, converted.apkBytes / 1024)
            let jarKB = max(1, converted.jarBytes / 1024)
            selfTestSteps[2].status = .passed("\(candidate.name): \(apkKB) KB APK → \(jarKB) KB JAR")
            reloadJVMLog()
        } catch {
            selfTestSteps[2].status = .failed(error.localizedDescription)
            return
        }

        // Step (d): Load that extension JAR and list its sources
        selfTestSteps[3].status = .running
        do {
            let sources = try await jvmHost.selfTestStepD_LoadJarAndListSources(
                jarPath: converted.jarPath,
                pkgName: converted.pkgName
            )
            let names = sources.map { "\($0.name) (\($0.lang))" }.joined(separator: ", ")
            selfTestSteps[3].status = .passed("Loaded \(sources.count) source(s): \(names.isEmpty ? "none" : names)")
        } catch {
            selfTestSteps[3].status = .failed(error.localizedDescription)
        }
    }

    // MARK: - Helpers

    private func reloadJVMLog() {
        jvmLogText = logger.readJVMLog()
    }

    @ViewBuilder
    private func stepIcon(_ status: StepStatus) -> some View {
        switch status {
        case .idle:
            Image(systemName: "circle")
                .foregroundStyle(.secondary)
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .passed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
        }
    }

    private func stepDetail(_ status: StepStatus) -> String? {
        switch status {
        case .idle: return nil
        case .running: return "Running…"
        case .passed(let msg): return msg
        case .failed(let msg): return msg
        }
    }

    private func stepDetailColor(_ status: StepStatus) -> Color {
        switch status {
        case .failed: return .red
        case .passed: return .green
        default: return .secondary
        }
    }

    @ViewBuilder
    private var diagnosticsRows: some View {
        let javaBundle = Bundle.main.resourceURL?.appendingPathComponent("java_bundle")
        let modulesFile = javaBundle?.appendingPathComponent("lib/modules")
        let modulesSize = modulesFile.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? UInt64 }
        let hostJar = Bundle.main.url(forResource: "anitail-extension-host", withExtension: "jar")

        LabeledContent("JVM Status", value: jvmHost.statusMessage)
        LabeledContent("JVM Running", value: jvmHost.isStarted ? "Yes" : "No")
        LabeledContent("java.home", value: javaBundle?.path ?? "Missing")
        LabeledContent("Host JAR", value: hostJar != nil ? "Bundled" : "Missing")
        LabeledContent(
            "lib/modules",
            value: modulesSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "Missing"
        )
        LabeledContent("Installed JARs", value: "\(jvmHost.installedExtensions.count)")
        LabeledContent("JVM Log File", value: logger.jvmLogFileURL.lastPathComponent)
    }

    private func triggerCopiedToast() {
        copiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedToast = false
        }
    }
}

private struct LogEntryRow: View {
    let entry: LogEntry

    private var badgeColor: Color {
        switch entry.level {
        case .debug: return .secondary
        case .info: return Theme.brand
        case .warning: return .orange
        case .error, .crash: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(entry.level.rawValue)
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(badgeColor)
                Text(entry.category)
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(AppLogger.lineDateFormatter.string(from: entry.timestamp))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}
