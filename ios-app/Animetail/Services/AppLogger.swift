import Foundation
import Observation
import UIKit

enum LogLevel: String, CaseIterable, Identifiable, Codable {
    case debug = "DBG"
    case info = "INF"
    case warning = "WRN"
    case error = "ERR"
    case crash = "CRS"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .debug: return "Debug"
        case .info: return "Info"
        case .warning: return "Warning"
        case .error: return "Error"
        case .crash: return "Crash"
        }
    }
}

struct LogEntry: Identifiable, Hashable {
    let id = UUID()
    let timestamp: Date
    let level: LogLevel
    let category: String
    let message: String

    var formattedLine: String {
        let ts = AppLogger.lineDateFormatter.string(from: timestamp)
        return "[\(ts)] [\(level.rawValue)] [\(category)] \(message)"
    }
}

private var gCrashLogPathString: String?

private let anitailUncaughtExceptionHandler: @convention(c) (NSException) -> Void = { exception in
    let report = """
    === UNCAUGHT EXCEPTION ===
    Name: \(exception.name.rawValue)
    Reason: \(exception.reason ?? "Unknown")
    Call Stack:
    \(exception.callStackSymbols.joined(separator: "\n"))
    """
    if let path = gCrashLogPathString {
        let url = URL(fileURLWithPath: path)
        try? report.write(to: url, atomically: true, encoding: .utf8)
    }
    AppLogger.shared.error("Uncaught exception: \(exception.name.rawValue) — \(exception.reason ?? "")", category: "Crash")
}

// MARK: - AppLogger

/// Centralized in-app and on-disk diagnostic logger.
/// Writes flushed logs to `Documents/Logs/anitail.log` and exposes `Documents/jvm.log`
/// (accessible via iOS Files app / LiveContainer Data folder), while capturing uncaught
/// exceptions and POSIX fatal signals to `Documents/Logs/last-crash.log`.
@Observable
final class AppLogger {
    static let shared = AppLogger()

    static let lineDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private(set) var entries: [LogEntry] = []
    private(set) var lastCrashReport: String?
    private(set) var jvmErrorLogs: [URL] = []

    let logsDirectory: URL
    let logFileURL: URL
    let jvmLogFileURL: URL
    let crashFileURL: URL

    private let ioQueue = DispatchQueue(label: "app.anitail.logger.io", qos: .utility)
    private let maxInMemoryEntries = 1000
    private let maxLogFileBytes: UInt64 = 2 * 1024 * 1024
    private var isInstalled = false

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        logsDirectory = docs.appendingPathComponent("Logs", isDirectory: true)
        logFileURL = logsDirectory.appendingPathComponent("anitail.log")
        jvmLogFileURL = docs.appendingPathComponent("jvm.log")
        crashFileURL = logsDirectory.appendingPathComponent("last-crash.log")
        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
    }

    func install() {
        guard !isInstalled else { return }
        isInstalled = true

        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        rotateIfNeeded()

        gCrashLogPathString = crashFileURL.path
        NSSetUncaughtExceptionHandler(anitailUncaughtExceptionHandler)
        anitail_install_crash_signal_handler(crashFileURL.path)

        refreshCrashReports()

        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let memMB = ProcessInfo.processInfo.physicalMemory / (1024 * 1024)

        info("─── Session started: AniTail \(version) (\(build)) · iOS \(osVersion) · RAM \(memMB) MB ───", category: "App")
        debug("Bundle path: \(Bundle.main.bundlePath)", category: "App")
        debug("JVM log path: \(jvmLogFileURL.path)", category: "App")

        if lastCrashReport != nil {
            warning("Previous crash report found at \(crashFileURL.lastPathComponent)", category: "Crash")
        }
        if !jvmErrorLogs.isEmpty {
            warning("Found \(jvmErrorLogs.count) JVM hs_err log(s) in Documents", category: "JVM")
        }
    }

    func log(_ message: String, level: LogLevel = .info, category: String = "App") {
        let entry = LogEntry(timestamp: Date(), level: level, category: category, message: message)
        let line = entry.formattedLine + "\n"

        ioQueue.async { [logFileURL] in
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: logFileURL.path),
                   let handle = try? FileHandle(forWritingTo: logFileURL) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                    try? handle.close()
                } else {
                    try? data.write(to: logFileURL, options: .atomic)
                }
            }
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.entries.append(entry)
            if self.entries.count > self.maxInMemoryEntries {
                self.entries.removeFirst(self.entries.count - self.maxInMemoryEntries)
            }
        }
    }

    func debug(_ message: String, category: String = "App") {
        log(message, level: .debug, category: category)
    }

    func info(_ message: String, category: String = "App") {
        log(message, level: .info, category: category)
    }

    func warning(_ message: String, category: String = "App") {
        log(message, level: .warning, category: category)
    }

    func error(_ message: String, category: String = "App") {
        log(message, level: .error, category: category)
    }

    func readJVMLog() -> String {
        (try? String(contentsOf: jvmLogFileURL, encoding: .utf8)) ?? ""
    }

    func clearJVMLog() {
        ioQueue.async { [jvmLogFileURL] in
            if let handle = try? FileHandle(forWritingTo: jvmLogFileURL) {
                try? handle.truncate(atOffset: 0)
                try? handle.close()
            } else {
                try? "".write(to: jvmLogFileURL, atomically: true, encoding: .utf8)
            }
        }
    }

    func refreshCrashReports() {
        let crashText = try? String(contentsOf: crashFileURL, encoding: .utf8)
        let docsDir = jvmLogFileURL.deletingLastPathComponent()
        let logFiles = (try? FileManager.default.contentsOfDirectory(
            at: logsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []
        let docFiles = (try? FileManager.default.contentsOfDirectory(
            at: docsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []
        let hsErrs = (logFiles + docFiles)
            .filter { $0.lastPathComponent.hasPrefix("hs_err_") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        DispatchQueue.main.async { [weak self] in
            self?.lastCrashReport = (crashText?.isEmpty == false) ? crashText : nil
            self?.jvmErrorLogs = hsErrs
        }
    }

    func clearLogs() {
        ioQueue.async { [logFileURL] in
            try? "".write(to: logFileURL, atomically: true, encoding: .utf8)
        }
        DispatchQueue.main.async { [weak self] in
            self?.entries.removeAll()
        }
    }

    func clearCrashReports() {
        ioQueue.async { [crashFileURL, jvmErrorLogs] in
            try? FileManager.default.removeItem(at: crashFileURL)
            for url in jvmErrorLogs {
                try? FileManager.default.removeItem(at: url)
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.lastCrashReport = nil
            self?.jvmErrorLogs = []
        }
    }

    func fullExportText(jvmStatus: String? = nil) -> String {
        var sections: [String] = []

        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let header = """
        AniTail iOS Diagnostic Log
        Version: \(version) (\(build))
        iOS: \(osVersion)
        JVM Status: \(jvmStatus ?? "Unknown")
        Exported: \(ISO8601DateFormatter().string(from: Date()))
        """
        sections.append(header)

        if let crash = lastCrashReport, !crash.isEmpty {
            sections.append(crash)
        }

        let jvmLog = readJVMLog()
        if !jvmLog.isEmpty {
            sections.append("=== JVM LOG (Documents/jvm.log) ===\n" + jvmLog)
        }

        if let diskLog = try? String(contentsOf: logFileURL, encoding: .utf8), !diskLog.isEmpty {
            sections.append("=== APP LOG ===\n" + diskLog)
        } else {
            let memLines = entries.map(\.formattedLine).joined(separator: "\n")
            sections.append("=== APP LOG ===\n" + memLines)
        }

        return sections.joined(separator: "\n\n")
    }

    private func rotateIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logFileURL.path),
              let size = attrs[.size] as? UInt64,
              size > maxLogFileBytes
        else { return }

        let backupURL = logsDirectory.appendingPathComponent("anitail.prev.log")
        try? FileManager.default.removeItem(at: backupURL)
        try? FileManager.default.moveItem(at: logFileURL, to: backupURL)
    }
}
