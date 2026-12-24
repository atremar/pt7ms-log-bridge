import Foundation
import os

/// Lightweight file logger with rotation.
///
/// Writes human-readable lines to the configured log file
/// (default `~/Documents/PT7MSbridge/bridge.log`, rotated at `maxBytes`,
/// keeping `maxFiles` rotated copies next to it). Also mirrors to os.Logger
/// so Console.app shows entries for the bundle. All mutable state is
/// confined to the serial `queue`.
final class BridgeLog: @unchecked Sendable {
    static let shared = BridgeLog()

    private let queue = DispatchQueue(label: "bridge.log")
    private var logURL: URL
    private let maxBytes = 1_000_000
    private let maxFiles = 5
    private let osLog = Logger(subsystem: "com.atremar.pt7ms.bridge", category: "app")
    /// Logger for pre-instance probes (static path resolution).
    private static let probeLog = Logger(subsystem: "com.atremar.pt7ms.bridge", category: "app")

    /// Persistent write handle, lazily opened once and kept across writes.
    private var handle: FileHandle?
    /// Bytes already in the current log file (size at open + bytes written
    /// since) — replaces a stat syscall per line.
    private var bytesInFile = 0
    /// Queue-confined timestamp style: `true` = UTC with `Z` suffix,
    /// `false` = local time with numeric offset.
    private var stampUTC: Bool

    private init(directory: URL? = nil) {
        let configuration = directory.map { (url: $0, utc: AppSettings.default.logTimestampUTC) }
            ?? Self.configuredLogConfiguration()
        try? FileManager.default.createDirectory(
            at: configuration.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        self.logURL = configuration.url
        self.stampUTC = configuration.utc
    }

    /// Local-time stamp formatter, reused across all writes instead of a
    /// fresh formatter per line. DateFormatter (unlike ISO8601DateFormatter)
    /// is Sendable-marked and thread-safe under Swift 6 strict concurrency.
    private static let localStampFormatter: DateFormatter = {
        // Same output the previous per-line ISO8601DateFormatter produced:
        // local time with numeric offset, e.g. 2026-12-12T11:45:00-0300.
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// UTC stamp formatter (the pre-WP-2 ISO8601 shape, e.g.
    /// `2026-12-15T22:42:59Z`) — the default for log lines.
    private static let utcStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// Resolves the configured log path and timestamp style without touching
    /// SettingsStore (which itself logs and may not exist yet): reads
    /// settings.json directly and falls back to the defaults on any failure.
    /// A missing file is the normal first-run case; a present-but-unreadable
    /// one is logged.
    private static func configuredLogConfiguration() -> (url: URL, utc: Bool) {
        // Unit tests exercise production code paths that log via
        // BridgeLog.shared. Redirect to a temp file so test runs never
        // touch the user's real bridge.log (and never read the real
        // settings.json from inside the test process).
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("pt7ms-bridge-tests.log")
            return (url, AppSettings.default.logTimestampUTC)
        }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PT7MS Bridge", isDirectory: true)
        let settingsURL = dir.appendingPathComponent("settings.json")
        if let data = try? Data(contentsOf: settingsURL) {
            do {
                let settings = try JSONDecoder().decode(AppSettings.self, from: data)
                return (settings.bridgeLogURL, settings.logTimestampUTC)
            } catch {
                probeLog.error("settings.json unreadable, using default log location: \(error.localizedDescription, privacy: .public)")
            }
        }
        return (AppSettings.default.bridgeLogURL, AppSettings.default.logTimestampUTC)
    }

    /// Switches the log file at runtime (after a settings change). Creates the
    /// parent directory; subsequent writes go to the new location.
    func updateLocation(_ url: URL) {
        queue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            self.closeHandle()
            self.logURL = url
        }
    }

    /// Switches the timestamp style at runtime (after a settings change);
    /// subsequent lines use the new style.
    func updateTimestampStyle(_ utc: Bool) {
        queue.async { [weak self] in
            self?.stampUTC = utc
        }
    }

    // Convenience entry points
    func info(_ message: String)  { write("INFO ", message); osLog.info("\(message, privacy: .public)") }
    func error(_ message: String) { write("ERROR", message); osLog.error("\(message, privacy: .public)") }

    /// Line format: `2026-12-12T11:45:00-0300 [LEVEL] message` (local) or
    /// `2026-12-12T14:45:00Z [LEVEL] message` (UTC, default). The handle
    /// stays open between writes; rotation runs before a line would push the
    /// file past `maxBytes` (the live file therefore never exceeds the cap).
    private func write(_ level: String, _ message: String) {
        queue.async { [self] in
            let stamp = (self.stampUTC ? Self.utcStampFormatter : Self.localStampFormatter)
                .string(from: Date())
            let data = Data("\(stamp) [\(level)] \(message)\n".utf8)
            guard self.ensureHandle() else {
                self.osLog.error("bridge.log unavailable at \(self.logURL.path, privacy: .public); line dropped.")
                return
            }
            if self.bytesInFile + data.count > self.maxBytes {
                self.rotate()
                guard self.ensureHandle() else {
                    self.osLog.error("bridge.log unavailable at \(self.logURL.path, privacy: .public); line dropped.")
                    return
                }
            }
            do {
                try self.handle?.write(contentsOf: data)
                self.bytesInFile += data.count
            } catch {
                // File output is down (disk full, permissions …); drop the
                // handle so the next line starts fresh. Do not recurse —
                // os log still mirrors every message.
                self.osLog.error("bridge.log write failed: \(error.localizedDescription, privacy: .public)")
                self.closeHandle()
            }
        }
    }

    // MARK: - Handle lifecycle

    /// Opens the write handle on demand (creating the file when missing) and
    /// seeds `bytesInFile` with the real size once per open.
    private func ensureHandle() -> Bool {
        if handle != nil { return true }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            guard FileManager.default.createFile(atPath: logURL.path, contents: nil) else {
                return false
            }
        }
        guard let opened = FileHandle(forWritingAtPath: logURL.path) else { return false }
        do {
            let end = try opened.seekToEnd()
            bytesInFile = Int(end)
            handle = opened
            return true
        } catch {
            osLog.error("bridge.log seek failed: \(error.localizedDescription, privacy: .public)")
            try? opened.close()
            return false
        }
    }

    private func closeHandle() {
        try? handle?.close()
        handle = nil
        bytesInFile = 0
    }

    /// Drops the eldest copy, shifts `<name>1…<name>(N-1)` to
    /// `<name>2…<name>N` and moves the live file to `<name>1`. Missing older
    /// copies are the normal case while the rotated set fills up. Failures
    /// are non-fatal: writing continues into the old file and the next line
    /// retries the rotation.
    private func rotate() {
        closeHandle()
        let fm = FileManager.default
        let dir = logURL.deletingLastPathComponent()
        let baseName = logURL.lastPathComponent
        do {
            let eldest = dir.appendingPathComponent(baseName + "\(maxFiles)")
            if fm.fileExists(atPath: eldest.path) {
                try fm.removeItem(at: eldest)
            }
            for index in stride(from: maxFiles - 1, through: 1, by: -1) {
                let from = dir.appendingPathComponent(baseName + "\(index)")
                if fm.fileExists(atPath: from.path) {
                    try fm.moveItem(at: from, to: dir.appendingPathComponent(baseName + "\(index + 1)"))
                }
            }
            try fm.moveItem(at: logURL, to: dir.appendingPathComponent(baseName + "1"))
        } catch {
            osLog.error("bridge.log rotation failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
