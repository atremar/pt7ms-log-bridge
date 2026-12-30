import Foundation
import Sparkle

/// Owns the Sparkle updater wiring (design doc "Auto-Update (Sparkle 2)",
/// 30.12.2026). The feed URL and the EdDSA public key live in Info.plist
/// (`SUFeedURL` / `SUPublicEDKey`); settings.json is the single source of
/// truth for the automatic check (`updateCheckEnabled`, default off) and
/// is bridged to Sparkle's preference on start and on `.settingsChanged`
/// — Sparkle's own UserDefaults copy is only a mirror, never the truth.
///
/// Started from `AppDelegate.applicationDidFinishLaunching` behind the
/// engines' XCTest guard: the test host runs the full app lifecycle, and
/// the updater must never fire a check (or persist Sparkle preferences)
/// under tests. The popover carries no update UI by design (no actions
/// there); the manual check lives in Settings → Updates.
@MainActor
final class UpdaterService: ObservableObject {
    static let shared = UpdaterService()

    private let controller: SPUStandardUpdaterController
    private var settingsObserver: NSObjectProtocol?
    private var started = false
    private var lastAppliedChecks: Bool?

    private init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    }

    /// Applies the current preference, then starts the updater. The
    /// preference is set BEFORE startup so the first launch never fires a
    /// check behind the user's back: default off means no network contact.
    func start() {
        guard !started else { return }
        started = true
        applyAutomaticChecks(SettingsStore.shared.settings.updateCheckEnabled)
        controller.startUpdater()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.applyAutomaticChecks(SettingsStore.shared.settings.updateCheckEnabled)
            }
        }
    }

    private func applyAutomaticChecks(_ enabled: Bool) {
        guard enabled != lastAppliedChecks else { return }
        lastAppliedChecks = enabled
        controller.updater.automaticallyChecksForUpdates = enabled
        BridgeLog.shared.info("Update auto-check: \(enabled ? "on" : "off").")
    }

    /// The Settings → Updates "Check now" button. Sparkle's standard user
    /// driver presents its own progress and availability UI; a failed feed
    /// fetch surfaces there (the appcast lives on GitHub Pages).
    func checkNow() {
        BridgeLog.shared.info("Checking for updates (manual).")
        controller.updater.checkForUpdates()
    }
}
