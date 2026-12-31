import SwiftUI
import AppKit
import Combine

/// Scenes: the status-item popover (MenuBarController) plus the main
/// management window (MainWindowView: General / Channels / About / Quit).
/// MenuBarExtra was replaced by a direct NSStatusItem: its label only
/// re-renders on interaction, so the icon color would not change on the fly.
extension Notification.Name {
    /// The fan-out history's "Retry failed" button: failed records of the
    /// enabled targets go back to pending and are re-offered.
    static let fanoutRetryFailed = Notification.Name("fanoutRetryFailed")
    /// The fan-out history's per-entry "Forget": removes the entry and its
    /// dedupe key (object: the dedupe key string).
    static let fanoutForgetEntry = Notification.Name("fanoutForgetEntry")
}

@main
struct PT7MSBridgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("PT7MS Bridge", id: "main") {
            MainWindowView()
                .environmentObject(StatusModel.shared)
                .environmentObject(FanoutStatusModel.shared)
                .environmentObject(SettingsStore.shared)
                .environmentObject(LegacyAgentStatus.shared)
                .environmentObject(QsoUploadUtilityMonitor.shared)
                .environmentObject(GlobalHotkeyController.shared)
        }
        .commands {
            // Menu-bar app: ⌘Q and the red X keep the Bridge alive in the
            // menu belt — the explicit Quit (sidebar / popover) is the
            // only way out (design doc "Lifecycle", 29.12.2026).
            CommandGroup(replacing: .appTermination) {}
        }
    }
}

/// Backing delegate: owns the services and lifecycle.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    /// True when running under XCTest: the test host launches the full app
    /// lifecycle, but the engines must NOT start — they would offer the real
    /// pending records and read the real Keychain with the test binary's
    /// ad-hoc signature (ACL mismatch → keychain password prompts on every
    /// test run).
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
    let statusModel = StatusModel.shared
    let fanoutModel = FanoutStatusModel.shared
    private lazy var importEngine = ImportEngine()
    private lazy var fanoutEngine = FanoutEngine()
    /// Observation channel (design doc "UDP ADIF" / "UDP-Listener-Rollen"):
    /// role Beobachtung — receives and logs only, deliberately not wired
    /// into the fan-out hub yet.
    private lazy var adifUdpChannel = UdpBroadcastChannel.udpInListener()
    /// Ingest pipeline for the UDP In listener in role Ingest (design doc
    /// "Rollen-Konfiguration und Ingest-Infrastruktur"). "Aus ist Aus"
    /// gate (decision 30.12.2026): the automatic retries pause while the
    /// listener is off or the role is not Ingest — pendings wait, the
    /// next 15 s tick after re-activation sends them.
    private lazy var udpIngestEngine = UdpIngestEngine(isChannelActive: {
        let settings = SettingsStore.shared.settings
        return settings.adifUdpEnabled && settings.adifUdpRole == .ingest
    })
    /// Ingest pipeline for the File In channel in role RUMlogNG Ingest —
    /// the channel's own store (`file-ingest.json`), no mixing. Same
    /// gate: the ingest retries pause while the file-in role is not
    /// Ingest (Compare = the ingest stretch is off).
    private lazy var fileInIngestEngine = UdpIngestEngine(
        store: Store(fileURL: FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PT7MS Bridge", isDirectory: true)
            .appendingPathComponent("file-ingest.json")),
        manualRetryNotification: .fileIngestManualRetry,
        resetNotification: .fileIngestReset,
        logPrefix: "File In ingest",
        isChannelActive: { SettingsStore.shared.settings.fileInRole == .ingest })
    /// File In channel: pick-and-process (design doc "ADIF-Rollen").
    private lazy var fileInChannel = FileInChannel()
    /// File-In watchfolder (design doc "File-In-Watchfolder"): the inbox
    /// drop is the second trigger for the File In channel — same parse,
    /// same role dispatch, same report flow.
    private lazy var fileInWatchfolder = FileInWatchfolder()
    /// File-In dry run (design doc "Upload-Invariante"): the Compare
    /// mode's read-only lookup against the enabled cloud targets.
    private lazy var fileInDryRunEngine = FileInDryRunEngine(fanoutEngine: fanoutEngine)
    private let menuBarController = MenuBarController()
    /// Sparkle auto-update (design doc "Auto-Update (Sparkle 2)") — lazy:
    /// the updater only exists once the guarded launch path touches it,
    /// so the test host never creates it.
    private lazy var updaterService = UpdaterService.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningTests else { return }
        statusModel.probeAutomationPermission()
        // Sparkle auto-update: starts behind the engines' XCTest guard —
        // tests never fire a check or touch Sparkle preferences.
        updaterService.start()
        importEngine.onStatusChange = { [weak self] state in
            Task { @MainActor in self?.statusModel.apply(state) }
        }
        importEngine.onCountsChange = { [weak self] pending, imported, failed, entries, didImport in
            Task { @MainActor in
                self?.statusModel.pendingCount = pending
                self?.statusModel.importedCount = imported
                self?.statusModel.failedCount = failed
                self?.statusModel.entries = entries
                if didImport {
                    self?.statusModel.lastImportAt = Date()
                }
            }
        }
        importEngine.start()

        fanoutEngine.onStateChange = { [weak self] state in
            Task { @MainActor in self?.fanoutModel.apply(state) }
        }
        fanoutEngine.onCountsChange = { [weak self] received, counts, entries in
            Task { @MainActor in
                self?.fanoutModel.updateCounts(received: received, counts: counts,
                                                entries: entries)
            }
        }
        fanoutEngine.onTargetAuthHalt = { [weak self] targetID, halted in
            Task { @MainActor in self?.fanoutModel.setAuthHalted(targetID, halted) }
        }
        fanoutModel.backfillCountProvider = { [weak self] tx in
            self?.fanoutEngine.pendingBackfillCount(for: tx) ?? 0
        }
        NotificationCenter.default.addObserver(
            forName: .fanoutRetryFailed, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.fanoutEngine.retryFailedUploads() }
        }
        NotificationCenter.default.addObserver(
            forName: .fanoutForgetEntry, object: nil, queue: .main
        ) { [weak self] notification in
            guard let key = notification.object as? String else { return }
            Task { @MainActor in self?.fanoutEngine.forgetEntry(dedupeKey: key) }
        }
        fanoutEngine.start()

        // ADIF UDP observation channel: state + per-datagram ticks into the
        // fanout status model; records stay unwired (no routing yet).
        adifUdpChannel.onStateChange = { [weak self] state in
            Task { @MainActor in self?.fanoutModel.applyAdifUdp(state) }
        }
        adifUdpChannel.onDatagram = { [weak self] in
            Task { @MainActor in self?.fanoutModel.adifUdpDatagramReceived() }
        }
        adifUdpChannel.onDatagramInfo = { [weak self] info in
            Task { @MainActor in self?.fanoutModel.applyAdifUdpDatagram(info) }
        }
        // Role dispatch (design doc "UDP-Listener-Rollen"): the role is read
        // live per datagram batch — a role change is effective without a
        // restart. Observation: log + archive are the surface; Ingest: the
        // pipeline imports the QSOs into RUMlogNG.
        adifUdpChannel.onRecords = { [weak self] records, kind in
            guard let self else { return }
            switch SettingsStore.shared.settings.adifUdpRole {
            case .ingest:
                self.udpIngestEngine.handleRecords(records, kind: kind)
            case .routing:
                self.fanoutEngine.handleRecords(records,
                                                 sourceFormat: UdpIngestEngine.formatLabel(for: kind),
                                                 channel: "UDP In")
            case .observation:
                break
            }
        }
        udpIngestEngine.onStateChange = { [weak self] state in
            Task { @MainActor in self?.fanoutModel.applyAdifUdpIngest(state) }
        }
        udpIngestEngine.onCountsChange = { [weak self] pending, imported, failed, entries in
            Task { @MainActor in
                self?.fanoutModel.applyAdifUdpIngestCounts(pending: pending,
                                                           imported: imported,
                                                           failed: failed,
                                                           entries: entries)
            }
        }
        udpIngestEngine.start()
        fileInIngestEngine.start()
        adifUdpChannel.start()

        // File In: the records flow per role (Compare → the mandatory
        // logbook check, RUMlogNG Ingest → the channel's own ingest store).
        fileInChannel.onRecords = { [weak self] records, format in
            guard let self else { return }
            switch SettingsStore.shared.settings.fileInRole {
            case .compare:
                // The check runs first; the import follows only after the
                // user confirms the delta (the report drives the dialog).
                self.fileInDryRunEngine.run(records: records)
            case .ingest:
                self.fileInIngestEngine.handleRecords(records,
                                                      kind: .rawAdif)
            }
        }
        // The confirm dialog's "Import" button: the delta import for
        // the dry run's missing QSOs — records and report come from the
        // dry run engine's retained last run.
        NotificationCenter.default.addObserver(
            forName: .fileInImportDelta, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      let run = self.fileInDryRunEngine.lastRun else { return }
                self.fanoutEngine.importFileInDelta(records: run.records,
                                                    report: run.report,
                                                    sourceFormat: "ADIF")
            }
        }
        fileInChannel.onState = { [weak self] state, fileName, recordCount in
            Task { @MainActor in
                self?.fanoutModel.applyFileIn(state, fileName: fileName,
                                              recordCount: recordCount)
            }
        }
        // The watchfolder's drop IS the start: parse + dispatch in one
        // step (Compare checks read-only, the delta import stays at the
        // report). Arm/disarm follows the settings toggle.
        fileInWatchfolder.onFile = { [weak self] url in
            self?.fileInChannel.processAndStart(at: url)
        }
        fileInWatchfolder.refresh()
        fileInDryRunEngine.onRunning = { [weak self] running in
            Task { @MainActor in self?.fanoutModel.applyDryRunRunning(running) }
        }
        fileInDryRunEngine.onProgress = { [weak self] done, total in
            Task { @MainActor in self?.fanoutModel.applyDryRunProgress(done: done, total: total) }
        }
        fileInDryRunEngine.onReport = { [weak self] report in
            Task { @MainActor in self?.fanoutModel.applyDryRunReport(report) }
        }
        fileInIngestEngine.onStateChange = { [weak self] state in
            Task { @MainActor in self?.fanoutModel.applyFileInIngest(state) }
        }
        fileInIngestEngine.onCountsChange = { [weak self] pending, imported, failed, entries in
            Task { @MainActor in
                self?.fanoutModel.applyFileInIngestCounts(pending: pending,
                                                          imported: imported,
                                                          failed: failed,
                                                          entries: entries)
            }
        }

        // Rival-uploader gate: QSO Upload Utility uploads the same
        // RUMlogNG broadcasts — parallel runs would upload every QSO
        // twice. The engine gates offers while it runs and re-offers
        // pending records once it quits.
        fanoutEngine.conflictGate = {
            QsoUploadUtilityMonitor.shared.isRunning
                ? "QSO Upload Utility is running" : nil
        }
        QsoUploadUtilityMonitor.shared.onRunningChange = { [weak self] running in
            guard !running else { return }
            self?.fanoutEngine.conflictCleared()
        }

        menuBarController.setup(statusModel: statusModel, fanoutModel: fanoutModel)
        GlobalHotkeyController.shared.refresh()

        // Legacy AutoImport agents duplicate imports into RUMlogNG —
        // surface them in the main window right from the first launch.
        LegacyAgentStatus.shared.scan()
    }

    func applicationWillTerminate(_ notification: Notification) {
        importEngine.stop()
        fanoutEngine.stop()
        adifUdpChannel.stop()
        udpIngestEngine.stop()
        fileInIngestEngine.stop()
        fileInWatchfolder.disarm()
        GlobalHotkeyController.shared.unregisterForShutdown()
    }

    /// Menu-bar app: closing the window (red X) keeps the Bridge alive in
    /// the menu belt — the explicit Quit is the only exit.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

/// Owns the menu bar status item and its popover. Updates the tinted icon
/// immediately whenever the status or fanout model changes, or settings
/// flip, plus a periodic probe so RUMlog start/stop shows on the fly
/// (no click needed).
@MainActor
final class MenuBarController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private weak var statusModel: StatusModel?
    private weak var fanoutModel: FanoutStatusModel?
    private var cancellables = Set<AnyCancellable>()
    private var probeTimer: Timer?
    /// Tinted icon cache per overall signal: `nsColor` spawns fresh NSColor
    /// instances on every call (NSColor is not Hashable), but only a handful
    /// of discrete colors exist — keyed here by the hashable signal.
    private var iconCache: [MenuBarSignal: NSImage] = [:]

    func setup(statusModel: StatusModel, fanoutModel: FanoutStatusModel) {
        self.statusModel = statusModel
        self.fanoutModel = fanoutModel

        popover.contentSize = NSSize(width: 296, height: 200)
        popover.behavior = .transient
        let popoverRoot = NSHostingController(rootView:
            MenuBarView()
                .environmentObject(statusModel)
                .environmentObject(fanoutModel)
                .environmentObject(SettingsStore.shared)
                .environmentObject(QsoUploadUtilityMonitor.shared)
        )
        // Auto-size the popover to the SwiftUI content so it grows with the
        // channel list (clublog comes later).
        popoverRoot.sizingOptions = .preferredContentSize
        popover.contentViewController = popoverRoot

        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        updateIcon()

        // Redraw the icon on every status-model, fanout-model or settings
        // mutation (the overall signal reads all three).
        statusModel.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &cancellables)
        fanoutModel.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &cancellables)
        SettingsStore.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &cancellables)
        QsoUploadUtilityMonitor.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &cancellables)

        // Periodic probe: RUMlogNG start/stop without any import event
        // still flips the icon color within ~5 s.
        probeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.statusModel?.refreshTargetStatus() }
        }
    }

    private func updateIcon() {
        guard let model = statusModel, let fanout = fanoutModel else { return }
        let settings = SettingsStore.shared.settings
        let signal = MenuBarSignal.resolve(healths: MenuBarSignal.currentHealths(
            status: model, fanout: fanout,
            qrzEnabled: settings.qrzEnabled,
            clublogEnabled: settings.clublogEnabled,
            conflict: QsoUploadUtilityMonitor.shared.isRunning))
        if let cached = iconCache[signal] {
            statusItem.button?.image = cached
            return
        }
        let icon = Self.tintedMenuBarIcon(color: signal.nsColor)
        iconCache[signal] = icon
        statusItem.button?.image = icon
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    /// macOS renders menu-bar icons as templates (forced monochrome), so we
    /// hand over a pre-tinted NSImage with isTemplate=false instead. Never
    /// force-unwraps: a missing SF Symbol falls back to a plainer symbol and,
    /// as a last resort, to a plain tinted bitmap — a menu-bar app must not
    /// crash at startup over an icon.
    static func tintedMenuBarIcon(color: NSColor) -> NSImage {
        let base = NSImage(systemSymbolName: "antenna.radiowaves.left.and.right",
                           accessibilityDescription: "PT7MS Bridge")
            ?? NSImage(systemSymbolName: "dot.radiowaves.left.and.right",
                       accessibilityDescription: "PT7MS Bridge")
        guard let base else {
            let shape = NSImage(size: NSSize(width: 16, height: 16))
            shape.lockFocus()
            color.setFill()
            NSRect(origin: .zero, size: shape.size).fill()
            shape.unlockFocus()
            shape.isTemplate = false
            return shape
        }
        let configured = base.withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) ?? base
        let tinted = configured.tinted(with: color)
        tinted.isTemplate = false
        return tinted
    }
}

extension NSImage {
    /// Returns a copy tinted with the given color (source-atop fill).
    func tinted(with color: NSColor) -> NSImage {
        let result = copy() as! NSImage
        result.lockFocus()
        color.set()
        NSRect(origin: .zero, size: result.size).fill(using: .sourceAtop)
        result.unlockFocus()
        return result
    }
}
