import Foundation

/// Loads and persists app settings as JSON
/// (`~/Library/Application Support/PT7MS Bridge/settings.json`).
///
/// The file is watched (the FldigiChannel re-arm pattern): an external
/// edit reloads live and posts `.settingsChanged`, making an outside
/// edit equivalent to a UI change (design doc "SettingsStore-File-
/// Watcher", 29.12.2026 — motivated by the autonomous test runs,
/// `docs/test-cases.md` Phase 7). Own writes cannot loop: the reload
/// compares the decoded content with the in-memory settings and only
/// applies actual changes, so the atomic write in `update` stays silent.
/// Atomic writes (own and external) replace the file — the watcher
/// re-arms after every event, the old fd is stale by definition.
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    @Published private(set) var settings: AppSettings

    private let fileURL: URL
    private var source: DispatchSourceFileSystemObject?

    init(directory: URL? = nil) {
        let dir = directory ?? Self.defaultDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("settings.json")
        if let data = try? Data(contentsOf: fileURL) {
            do {
                settings = try JSONDecoder().decode(AppSettings.self, from: data)
            } catch {
                // A missing file (fresh install) is normal and stays
                // silent; a present-but-unreadable file must not reset all
                // settings without a trace.
                settings = .default
                BridgeLog.shared.error("settings.json unreadable, using defaults: \(error.localizedDescription)")
            }
        } else {
            settings = .default
        }
        armWatcher()
    }

    /// Default settings directory. Unit tests run production code that
    /// reads settings via `SettingsStore.shared` (fan-out engine tests) —
    /// redirect to a temp directory so test runs never read or overwrite
    /// the user's real settings.json (same pattern as BridgeLog's test
    /// redirect).
    private static func defaultDirectory() -> URL {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("pt7ms-bridge-tests-settings", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PT7MS Bridge", isDirectory: true)
    }

    // MARK: - Watcher

    private func armWatcher() {
        let fd = open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else {
            // No file yet (fresh install): nothing to watch. `update`
            // creates the file and re-arms; an external creation before
            // the first own write stays invisible until then (rare edge,
            // documented in the design doc).
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.fileEvent() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    private func rearmWatcher() {
        source?.cancel()
        source = nil
        armWatcher()
    }

    private func fileEvent() {
        rearmWatcher()
        reloadFromDisk()
    }

    /// Reads and decodes the file; applies only actual changes — the
    /// equality check keeps own writes (which already applied and posted)
    /// from re-posting `.settingsChanged`.
    private func reloadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoded: AppSettings
        do {
            decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            // A partial or corrupt file: keep the current settings; the
            // next event re-reads. Atomic writers make this rare.
            BridgeLog.shared.error("settings.json reload failed, keeping current settings: \(error.localizedDescription)")
            return
        }
        guard decoded != settings else { return }
        BridgeLog.shared.info("settings.json changed externally.")
        apply(decoded)
    }

    // MARK: - Persistence

    func update(_ newSettings: AppSettings) {
        do {
            let encoded = try JSONEncoder().encode(newSettings)
            try encoded.write(to: fileURL, options: .atomic)
        } catch {
            // The UI already shows the new values; without a log line the
            // next launch would silently revert to the old file contents.
            BridgeLog.shared.error("Failed to persist settings: \(error.localizedDescription)")
        }
        if source == nil {
            // The first own write created the file — the watcher could not
            // arm before it existed.
            armWatcher()
        }
        apply(newSettings)
    }

    /// The shared tail of `update` and the external reload: swap the
    /// settings, switch the BridgeLog style/location before logging so the
    /// change lands with the new configuration, log the changed keys and
    /// notify the engines.
    private func apply(_ newSettings: AppSettings) {
        let logMoved = newSettings.bridgeLogPath != settings.bridgeLogPath
        let stampStyleChanged = newSettings.logTimestampUTC != settings.logTimestampUTC
        let changedKeys = settings.changedKeys(vs: newSettings)
        settings = newSettings
        if stampStyleChanged {
            BridgeLog.shared.updateTimestampStyle(newSettings.logTimestampUTC)
        }
        if logMoved {
            BridgeLog.shared.updateLocation(newSettings.bridgeLogURL)
        }
        if !changedKeys.isEmpty {
            BridgeLog.shared.info("Settings changed: \(changedKeys.joined(separator: ", "))")
        }
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }
}

extension Notification.Name {
    static let settingsChanged = Notification.Name("settingsChanged")
}