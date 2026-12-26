import Foundation

/// Loads and persists app settings as JSON
/// (`~/Library/Application Support/PT7MS Bridge/settings.json`).
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    @Published private(set) var settings: AppSettings

    private let fileURL: URL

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

    func update(_ newSettings: AppSettings) {
        let logMoved = newSettings.bridgeLogPath != settings.bridgeLogPath
        let stampStyleChanged = newSettings.logTimestampUTC != settings.logTimestampUTC
        // Compact change line instead of a full-struct dump: the operator
        // sees what changed and when, without the noise.
        let changedKeys = settings.changedKeys(vs: newSettings)
        settings = newSettings
        do {
            let encoded = try JSONEncoder().encode(newSettings)
            try encoded.write(to: fileURL, options: .atomic)
        } catch {
            // The UI already shows the new values; without a log line the
            // next launch would silently revert to the old file contents.
            BridgeLog.shared.error("Failed to persist settings: \(error.localizedDescription)")
        }
        if stampStyleChanged {
            // Apply before logging so the change lands with the new style.
            BridgeLog.shared.updateTimestampStyle(newSettings.logTimestampUTC)
        }
        if logMoved {
            // Switch before logging so the change lands in the new file.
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
