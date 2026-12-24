import Foundation
import AppKit

/// Watches for QSO Upload Utility (de.dl2rum.QSO-Upload-Utility — the
/// RUMlogNG author's companion uploader). It listens to the same RUMlogNG
/// UDP broadcasts and uploads to the same cloud logbooks, so running it in
/// parallel with the bridge's cloud TX would upload every QSO twice. The
/// fan-out engine gates uploads while it runs, the settings UI blocks
/// arming, and the menu bar icon shows attention. Hidden counts as
/// running — only quitting the app lifts the gate.
@MainActor
final class QsoUploadUtilityMonitor: ObservableObject {
    static let shared = QsoUploadUtilityMonitor()

    /// The rival uploader's bundle identifier (verified against the
    /// installed app, 24.12.2026).
    static let conflictBundleID = "de.dl2rum.QSO-Upload-Utility"
    /// App-name fallback in case a future version changes the bundle id.
    static let conflictAppName = "QSO Upload Utility"

    @Published private(set) var isRunning: Bool = false

    /// Fired on every running-state flip; the AppDelegate wires it to the
    /// fan-out engine so pending records re-offer once the conflict ends.
    var onRunningChange: ((Bool) -> Void)?

    private var observers: [NSObjectProtocol] = []

    private init() {
        observeWorkspace()
        refresh()
    }

    /// Pure matcher — unit-tested. The bundle id is the stable key; the
    /// app name is the fallback.
    static func isConflict(bundleID: String?, appName: String?) -> Bool {
        if let bundleID, bundleID == conflictBundleID { return true }
        if let appName, appName.contains(conflictAppName) { return true }
        return false
    }

    /// Re-scans the running applications; called at init and on every app
    /// launch/terminate notification.
    @discardableResult
    func refresh() -> Bool {
        let running = NSWorkspace.shared.runningApplications.contains {
            Self.isConflict(bundleID: $0.bundleIdentifier,
                            appName: $0.localizedName)
        }
        setRunning(running)
        return running
    }

    private func setRunning(_ running: Bool) {
        guard isRunning != running else { return }
        isRunning = running
        BridgeLog.shared.info(running
            ? "QSO Upload Utility is running — cloud uploads gated (parallel runs would upload every QSO twice)."
            : "QSO Upload Utility has quit — cloud uploads can resume.")
        onRunningChange?(running)
    }

    /// Live observation: any app launch or terminate re-checks the set.
    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
    }

    /// Graceful quit of the rival uploader — user-triggered button in the
    /// settings UI, never automatic. Returns false when it is not running.
    @discardableResult
    func requestQuit() -> Bool {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            Self.isConflict(bundleID: $0.bundleIdentifier, appName: $0.localizedName)
        }) else { return false }
        let requested = app.terminate()
        BridgeLog.shared.info(requested
            ? "Quit requested for QSO Upload Utility (settings UI button)."
            : "QSO Upload Utility declined the quit request.")
        return requested
    }
}
