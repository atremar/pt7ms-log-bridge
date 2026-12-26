import Foundation
import AppKit

/// The hub: routes QSOs from RX channels through dedupe into the ingest TX
/// channel (RUMlogNG SaveAdif), owns the store, retries and status emission.
/// Channels own transport + format parsing; the hub owns all pipeline state.
@MainActor
final class ImportEngine {

    enum EngineState {
        case idle, watching, importing, awaitingPermission, waitingForSource,
             rumlogNotRunning, disabled, error(String)
    }

    var onStatusChange: ((EngineState) -> Void)?
    /// Emitted after store mutations: (pendingCount, importedCount, failedCount, entries, didImport).
    var onCountsChange: ((_ pending: Int, _ imported: Int, _ failed: Int, _ entries: [ImportEntry], _ didImport: Bool) -> Void)?

    private let channel = FldigiChannel()
    private let ingest = RumlogNGIngest()
    private var store: Store
    private var retryTimer: Timer?
    private var isImporting = false
    private var isRunning = false
    /// Mirrors `AppSettings.fldigiEnabled`; "off is off" — watch, import and
    /// retry all stop, pending records keep waiting.
    private var fldigiEnabled = false

    init(logPath: URL? = nil) {
        store = Store(settings: SettingsStore.shared.settings)
        channel.onRecords = { [weak self] records in self?.handleRecords(records) }
        channel.onState = { [weak self] state in self?.handleChannelState(state) }
        observeManualImport()
        observeClearHistory()
        observeReset()
        observeSettingsChange()
    }

    func start() {
        isRunning = true
        BridgeLog.shared.info("PT7MS Bridge starting.")
        guard SettingsStore.shared.settings.fldigiEnabled else {
            fldigiEnabled = false
            BridgeLog.shared.info("fldigi channel disabled in settings; no watch, no imports, no retries.")
            onStatusChange?(.disabled)
            return
        }
        fldigiEnabled = true
        onStatusChange?(.watching)
        // Permission check here, not in init: onStatusChange is wired after
        // construction, an init-time emission would be swallowed.
        // Guarded by isRumlogRunning(): an Apple event sent to a non-running
        // app would LAUNCH RUMlogNG, violating the never-launch policy.
        if isRumlogRunning() {
            probePermission()
        }
        channel.start()
        scheduleRetryTimer()
    }

    func stop() {
        isRunning = false
        BridgeLog.shared.info("PT7MS Bridge stopping.")
        channel.stop()
        retryTimer?.invalidate()
        retryTimer = nil
        // Debounced persistence: nothing may be lost on teardown.
        store.flushNow()
    }

    /// TCC probe off the main actor: `tell application id … name` blocks for
    /// the full Apple event round trip when RUMlogNG is slow, so the badge is
    /// emitted when the probe has returned instead of freezing the menu bar
    /// start. Guarded by isRumlogRunning() at the call site (never-launch
    /// policy).
    private func probePermission() {
        Task { [weak self] in
            let granted = await RumlogImporter.checkAutomationPermission()
            guard let self, self.isRunning, !granted else { return }
            self.onStatusChange?(.awaitingPermission)
        }
    }

    // MARK: - Pipeline

    private func handleRecords(_ records: [AdifRecord]) {
        let fresh = store.add(records)
        let duplicates = records.count - fresh.count
        if duplicates > 0 {
            BridgeLog.shared.info("fldigi: \(duplicates) duplicate(s) ignored (already imported).")
        }
        emitCounts()
        guard !fresh.isEmpty else { return }
        ingestRecords(fresh)
    }

    private func handleChannelState(_ state: ChannelState) {
        switch state {
        case .up: onStatusChange?(.watching)
        case .waiting: onStatusChange?(.waitingForSource)
        case .failed(let message): onStatusChange?(.error(message))
        }
    }

    // MARK: - Retry

    /// Periodic fallback: file events may never come (RUMlog was down, or the
    /// Automation permission was missing at import time) — re-offer pending
    /// records every 60 s while RUMlogNG is reachable.
    private func scheduleRetryTimer() {
        // 15 s (26.12.2026, vorher 60 s): the tick is a cheap probe (RUMlogNG
        // running check + pending count) — the shorter wait serves the
        // impatient operator after starting RUMlogNG.
        retryTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.retryPending() }
        }
    }

    private func retryPending() async {
        guard !isImporting else { return }
        let pending = store.pending.map(\.record)
        // Only probe RUMlogNG (AppleEvent) when there is something to send.
        guard !pending.isEmpty, isRumlogRunning() else { return }
        guard await RumlogImporter.checkAutomationPermission() else { return }
        BridgeLog.shared.info("Retry: \(pending.count) pending record(s).")
        ingestRecords(pending)
    }

    /// Manual retrigger ("Send pending now" button): failed records are
    /// requeued, then everything not yet imported is sent again. pollNow()
    /// delivers asynchronously, so records parsed from a fresh source read
    /// arrive as their own batch through handleRecords — same dedupe and
    /// pending guarantees, separate import run.
    func retryAll() {
        guard fldigiEnabled else {
            BridgeLog.shared.info("fldigi channel disabled; \(store.pendingCount) pending record(s) stay pending (no retry).")
            return
        }
        store.markPending(store.failed.map(\.record))
        channel.pollNow()
        let pending = store.pending.map(\.record)
        guard !pending.isEmpty else { return }
        ingestRecords(pending)
    }

    // MARK: - Ingest

    /// Entry to one import cycle. The synchronous part is the reentrancy
    /// gate, the busy flag and the .importing status; triggers that fire
    /// while a send is in flight are dropped with a log line — their records
    /// stay pending, and the 60 s retry timer (or the next manual retrigger)
    /// picks them up. The blocking work happens in runIngest(_:), with the
    /// AppleScript send executing off the main actor.
    private func ingestRecords(_ records: [AdifRecord]) {
        guard !isImporting else {
            BridgeLog.shared.info("Import already in flight; \(records.count) record(s) stay pending for the next retry.")
            return
        }
        isImporting = true
        onStatusChange?(.importing)
        Task { [weak self] in
            await self?.runIngest(records)
        }
    }

    /// One import cycle: state mutations, store writes and status emissions
    /// stay on the main actor; the AppleScript send (and the optional
    /// verification export) run on a detached task and resume here.
    private func runIngest(_ records: [AdifRecord]) async {
        // Terminal state for this cycle: error paths must not be overwritten
        // back to .watching by the defer (permission badge used to vanish).
        var endState: EngineState = .watching
        defer {
            isImporting = false
            // A toggle to disabled during the send must not be overwritten
            // back to an active state by this cycle's end state.
            onStatusChange?(fldigiEnabled ? endState : .disabled)
        }

        guard isRumlogRunning() else {
            // Policy: never launch RUMlogNG ourselves; show status, keep pending.
            BridgeLog.shared.error("RUMlogNG is not running; \(records.count) record(s) stay pending.")
            endState = .rumlogNotRunning
            onStatusChange?(.rumlogNotRunning)
            return
        }

        do {
            try await ingest.send(records)
            store.markImported(records)
            BridgeLog.shared.info("Imported \(records.count) record(s) to RUMlogNG.")
            if let archived = store.archiveBatch(records, ok: true) {
                BridgeLog.shared.info("Batch archived to \(archived.path).")
            }
            await channel.clearSourceIfSafe()
            emitCounts(didImport: true)
            if store.settings.verifyImports {
                await verifyImport(records)
            }
        } catch {
            let scriptError = error as? RumlogScriptError
            let message = scriptError?.message ?? error.localizedDescription
            BridgeLog.shared.error("Import failed for \(records.count) record(s): \(message)")
            if let archived = store.archiveBatch(records, ok: false) {
                BridgeLog.shared.info("Failed batch archived to \(archived.path).")
            }
            if scriptError?.code == -1743 {
                // Missing Automation permission (TCC) — keep records pending so
                // the periodic retry / manual retrigger can send them once granted.
                endState = .awaitingPermission
                onStatusChange?(.awaitingPermission)
            } else {
                endState = .error("Import failed: \(message)")
                onStatusChange?(.error("Import failed: \(message)"))
                store.markFailed(records)
            }
            emitCounts()
        }
    }

    private func isRumlogRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == RumlogImporter.bundleID
        }
    }

    /// Cross-checks that the imported records are now present in RUMlogNG's log
    /// (ReadAdif exports everything from the given SQL datetime). The export
    /// runs off the main actor; parsing and comparison resume after it.
    private func verifyImport(_ records: [AdifRecord]) async {
        // Never-launch policy: the ReadAdif Apple event would launch a
        // just-quit RUMlogNG in the timing window right after SaveAdif.
        guard isRumlogRunning() else {
            BridgeLog.shared.error("Verification skipped: RUMlogNG no longer running (never-launch policy).")
            return
        }
        // RUMlogNG compares UTC (probe 13.12.2026); its exact boundary
        // behaviour (>= vs >) is undocumented, so the anchor starts 60s early
        // to be safely inclusive.
        guard let anchor = records.compactMap(\.qsoDateTime).min()?.addingTimeInterval(-60) else {
            BridgeLog.shared.info("Verification skipped: no parsable QSO date/time in batch.")
            return
        }
        do {
            let exported = try await RumlogImporter.readAdifSince(anchor)
            let remote = AdifFormatParser().parse(exported).records
            let missing = records.filter { rec in !remote.contains { rec.isSameQso(as: $0) } }
            if missing.isEmpty {
                BridgeLog.shared.info("Verified \(records.count) record(s) present in RUMlogNG.")
            } else {
                let sample = missing.map(\.call).prefix(3).joined(separator: ", ")
                BridgeLog.shared.error("Verification FAILED: \(missing.count)/\(records.count) record(s) missing after import (\(sample)…).")
            }
        } catch {
            let message = (error as? RumlogScriptError)?.message ?? error.localizedDescription
            BridgeLog.shared.error("Verification failed (could not read RUMlogNG log): \(message)")
        }
    }

    // MARK: - Notifications

    private func observeManualImport() {
        NotificationCenter.default.addObserver(
            forName: .init("manualImport"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.retryAll() }
        }
    }

    /// "Clear history" (History tab): drops imported entries from the visible
    /// history. Dedupe keys stay, so fldigi's log.adif cannot re-import QSOs
    /// that are already in RUMlogNG.
    func clearHistory() {
        let removed = store.importedCount
        store.clearHistory()
        BridgeLog.shared.info("History cleared: \(removed) imported entr\(removed == 1 ? "y" : "ies") removed; dedupe memory kept.")
        emitCounts()
    }

    private func observeClearHistory() {
        NotificationCenter.default.addObserver(
            forName: .clearHistory, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.clearHistory() }
        }
    }

    /// "Reset all" (History tab): full ingest reset — every entry plus the
    /// dedupe memory. The confirmation dialog warns that log.adif content
    /// re-imports (duplicates in RUMlogNG).
    func resetAll() {
        let removed = store.clearAll()
        BridgeLog.shared.info("Ingest reset: \(removed) entr\(removed == 1 ? "y" : "ies") removed; dedupe memory cleared.")
        emitCounts()
    }

    private func observeReset() {
        NotificationCenter.default.addObserver(
            forName: .resetIngest, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resetAll() }
        }
    }

    /// Reacts to settings changes: rebuilds the store with the real settings
    /// (the archive toggle gates batch backups; history is always kept) and
    /// lets the channel re-arm when the fldigi log path changed.
    private func observeSettingsChange() {
        NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applySettings() }
        }
    }

    private func applySettings() {
        store = Store(settings: SettingsStore.shared.settings)
        emitCounts()
        let enabled = SettingsStore.shared.settings.fldigiEnabled
        if enabled != fldigiEnabled {
            setFldigiEnabled(enabled)
        }
        channel.update(path: SettingsStore.shared.settings.fldigiLogURL)
    }

    /// Runtime toggle for the fldigi stretch. Only called on an actual
    /// change — `FldigiChannel.start()` is not idempotent, so a re-arm
    /// without a prior stop would leak the old file watcher.
    private func setFldigiEnabled(_ enabled: Bool) {
        fldigiEnabled = enabled
        if enabled {
            BridgeLog.shared.info("fldigi channel enabled; resuming watch.")
            onStatusChange?(.watching)
            if isRumlogRunning() {
                probePermission()
            }
            channel.start()
            if retryTimer == nil {
                scheduleRetryTimer()
            }
        } else {
            BridgeLog.shared.info("fldigi channel disabled; \(store.pendingCount) pending record(s) keep waiting.")
            channel.stop()
            retryTimer?.invalidate()
            retryTimer = nil
            onStatusChange?(.disabled)
        }
    }

    /// History tail handed to the UI: renders stay bounded no matter how
    /// long the history grows (review C-15). The status counts keep spanning
    /// all entries.
    private static let historyTailLimit = 200

    private func emitCounts(didImport: Bool = false) {
        onCountsChange?(store.pendingCount, store.importedCount, store.failedCount,
                        Array(store.entries.suffix(Self.historyTailLimit)), didImport)
    }
}

extension Notification.Name {
    static let clearHistory = Notification.Name("clearHistory")
    static let resetIngest = Notification.Name("resetIngest")
}
