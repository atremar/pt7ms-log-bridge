import Foundation
import AppKit
import ServiceManagement

/// Thin wrapper around SMAppService for the "Start at login" toggle.
/// launchd is the single source of truth for the login-item state —
/// nothing is mirrored into settings.json, so the toggle can never drift
/// from what System Settings shows.
enum LoginItemService {
    /// View-facing mirror of `SMAppService.Status`; `.notRegistered` and
    /// `.notFound` both map to `.off` (nothing meaningful to show).
    enum State {
        case enabled
        case off
        case needsApproval
    }

    /// Registration binds the app's CURRENT path — a Debug build would
    /// register itself into Login Items and break on the next clean
    /// build. Pure path check, unit-tested.
    static func isInstallLocation(bundlePath: String, home: String) -> Bool {
        bundlePath.hasPrefix("/Applications/")
            || bundlePath.hasPrefix(home + "/Applications/")
    }

    @MainActor static var state: State {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .needsApproval
        default: .off
        }
    }

    @MainActor static var isAtInstallLocation: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return isInstallLocation(bundlePath: Bundle.main.bundleURL.path, home: home)
    }

    /// The toggle re-reads the live status right after a change, so a
    /// failed register/unregister snaps back visibly instead of sticking.
    @MainActor static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
                BridgeLog.shared.info("Login item registered (SMAppService).")
            } else {
                try SMAppService.mainApp.unregister()
                BridgeLog.shared.info("Login item removed (SMAppService).")
            }
        } catch {
            BridgeLog.shared.error("Login item change failed: \(error.localizedDescription)")
        }
    }

    @MainActor static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
