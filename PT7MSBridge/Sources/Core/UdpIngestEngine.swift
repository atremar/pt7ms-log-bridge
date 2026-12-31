import Foundation
import AppKit

/// Ingest pipeline for the UDP In listener in role Ingest (design doc
/// "UDP-Listener-Rollen" + "Rollen-Konfiguration und Ingest-Infrastruktur"):
/// QSOs from sources that are NOT in the SSOT yet (WSJT-X, VarAC, …) are
/// deduplicated against the channel's own store (`udp-ingest.json` — own
/// history, no mixing with the fldigi store or the fan-out store) and
/// imported into RUMlogNG via SaveAdif. The loop closes through the SSOT:
/// RUMlogNG broadcasts the QSO back and the fan-out listener routes it to
/// the clouds — that broadcast is also the ingest's verification, so this
/// pipeline deliberately has no ReadAdif verification of its own.
///
/// Policies inherited from the fldigi ingest: never launch RUMlogNG
/// (records stay pending), missing Automation permission keeps records
/// pending with a visible state, a retry timer re-offers pending records,
/// failed records wait for the manual retrigger.
@MainActor
final class UdpIngestEngine {
    enum State: Equatable {
        case idle, importing, awaitingPermission, rumlogNotRunning, error(String)
    }

    /// The channel's own store file — own history, no mixing with the fldigi
    /// store (`store.json`) or the fan-out store (`fanout.json`).
    private static func defaultStoreURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PT7MS Bridge", isDirectory: true)
            .appendingPathComponent("udp-ingest.json")
    }

    /// 15 s (26.12.2026, vorher 60 s): the tick is a cheap probe — the
    /// shorter wait serves the impatient operator after starting RUMlogNG.
    /// Covers both instances: UDP-In ingest and File-In RUMlogNG ingest.
    private static let retryInterval: TimeInterval = 15

    let store: Store
    private let sender: ([AdifRecord]) async throws -> Void
    private let isRumlogRunning: () -> Bool
    /// Per-instance notification names: two engine instances (UDP In ingest,
    /// File In ingest) must not react to each other's reset/retry.
    private let manualRetryNotification: Notification.Name
    private let resetNotification: Notification.Name
    /// Log prefix per instance: two engines (UDP In ingest, File In
    /// ingest) share this class — a hardcoded prefix misattributed the
    /// File In path in the bridge log (finding 30.12.2026).
    private let logPrefix: String
    /// "Aus ist Aus" gate (decision 30.12.2026, same philosophy as the
    /// fldigi channel and the cloud-TX opt-ins): automatic retries (timer
    /// and auto-drain) pause while the channel is not active — the
    /// closure reads the live settings (listener toggle + role for UDP
    /// In, file-in role for File In). Manual retrigger stays an explicit
    /// user action and is NOT gated. `nil` keeps the engine always
    /// active (tests).
    private let isChannelActive: () -> Bool
    private var isRunning = false
    private var isImporting = false
    /// Set when records arrive while an import is in flight — the defer's
    /// auto-drain sends them immediately. Error-path pendings do NOT set it
    /// (they wait for the retry timer / manual retrigger — an immediate
    /// re-send after a TCC failure would just fail again).
    private var hasQueuedArrivals = false
    private var retryTimer: Timer?

    var onStateChange: ((State) -> Void)?
    /// (pending, imported, failed, entries) after every store mutation.
    var onCountsChange: ((_ pending: Int, _ imported: Int, _ failed: Int,
                          _ entries: [ImportEntry]) -> Void)?

    /// `sender` and `isRumlogRunning` are injectable so tests can drive the
    /// pipeline without AppleScript or a running RUMlogNG.
    init(store: Store? = nil,
         sender: (([AdifRecord]) async throws -> Void)? = nil,
         isRumlogRunning: (() -> Bool)? = nil,
         manualRetryNotification: Notification.Name = .udpIngestManualRetry,
         resetNotification: Notification.Name = .udpIngestReset,
         logPrefix: String = "UDP In ingest",
         isChannelActive: (() -> Bool)? = nil) {
        self.manualRetryNotification = manualRetryNotification
        self.resetNotification = resetNotification
        self.logPrefix = logPrefix
        self.isChannelActive = isChannelActive ?? { true }
        self.store = store ?? Store(fileURL: Self.defaultStoreURL(),
                                    settings: AppSettings.default)
        self.sender = sender ?? { records in
            try await RumlogNGIngest().send(records)
        }
        self.isRumlogRunning = isRumlogRunning ?? {
            NSWorkspace.shared.runningApplications.contains {
                $0.bundleIdentifier == RumlogImporter.bundleID
            }
        }
        observeManualRetry()
        observeReset()
    }

    /// Manual retrigger from the channel page ("Send pending now").
    private func observeManualRetry() {
        NotificationCenter.default.addObserver(
            forName: manualRetryNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.retryAll() }
        }
    }

    /// Full reset from the channel page ("Reset all…"): entries AND the
    /// dedupe memory — a re-send of the same QSO is imported again.
    private func observeReset() {
        NotificationCenter.default.addObserver(
            forName: resetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resetAll() }
        }
    }

    /// Clears the channel's own history and the dedupe memory (the N1MM
    /// "Reset all…" semantics, scoped to the udp-ingest store).
    func resetAll() {
        let removed = store.clearAll()
        BridgeLog.shared.info("\(logPrefix) reset: \(removed) entr\(removed == 1 ? "y" : "ies") removed; dedupe memory cleared.")
        emitCounts()
    }

    func start() {
        isRunning = true
        startRetryTimer()
        emitCounts()
    }

    func stop() {
        isRunning = false
        retryTimer?.invalidate()
        retryTimer = nil
    }

    /// Role dispatch entry: records from the UDP In listener while the role
    /// is Ingest. The store's dedupe IS the echo rule — a QSO already
    /// ingested is logged and ignored instead of being sent to RUMlogNG
    /// again (misconfigured echo, re-send from the source).
    ///
    /// The store IS the queue: arrivals are ALWAYS added, even while an
    /// import is in flight (dropping them would lose QSOs). Only the send
    /// is serialized — in-flight arrivals stay pending and the retry timer
    /// picks them up after the current send completes.
    func handleRecords(_ records: [AdifRecord],
                       kind: UdpBroadcastChannel.DatagramKind) {
        guard isRunning else { return }
        let fresh = store.add(records, sourceFormat: Self.formatLabel(for: kind))
        let duplicates = records.count - fresh.count
        if duplicates > 0 {
            BridgeLog.shared.info("\(logPrefix): \(duplicates) duplicate(s) ignored (already ingested).")
        }
        emitCounts()
        guard !fresh.isEmpty else { return }
        if isImporting {
            hasQueuedArrivals = true
            BridgeLog.shared.info("\(logPrefix): \(fresh.count) record(s) queued while an import is in flight.")
            return
        }
        Task { @MainActor in await runIngest(fresh) }
    }

    /// Compact format label for the History column.
    static func formatLabel(for kind: UdpBroadcastChannel.DatagramKind) -> String {
        switch kind {
        case .n1mmContact: return "N1MM"
        case .envelope: return "Envelope"
        case .rawAdif: return "ADIF"
        case .foreignXML: return "XML"
        }
    }

    /// Manual retrigger ("Send pending now"): failed records go back to
    /// pending and everything unsent is sent again.
    func retryAll() {
        guard isRunning, !isImporting else { return }
        let unsent = (store.pending + store.failed).map(\.record)
        guard !unsent.isEmpty else { return }
        store.markPending(unsent)
        emitCounts()
        Task { @MainActor in await runIngest(unsent) }
    }

    private func runIngest(_ records: [AdifRecord]) async {
        // Terminal state for this cycle: error paths must not be overwritten
        // back to .idle by the defer.
        var endState: State = .idle
        defer {
            isImporting = false
            onStateChange?(endState)
            // Auto-drain: records that arrived while this import was in flight
            // are sent immediately — no 60 s wait for the retry timer. The
            // chain terminates when no arrivals are queued (error-path
            // pendings wait for the retry timer instead — an immediate
            // re-send after a TCC failure would just fail again).
            drainQueuedArrivals()
        }
        isImporting = true
        onStateChange?(.importing)

        guard isRumlogRunning() else {
            // Policy: never launch RUMlogNG ourselves; records stay pending
            // and the retry timer re-offers them. The terminal state is
            // emitted ONCE — by the defer (single-emission contract).
            BridgeLog.shared.error("\(logPrefix): RUMlogNG is not running; \(records.count) record(s) stay pending.")
            endState = .rumlogNotRunning
            return
        }

        do {
            try await sender(records)
            store.markImported(records)
            BridgeLog.shared.info("\(logPrefix): imported \(records.count) record(s) to RUMlogNG.")
            emitCounts()
            // No ReadAdif verification here — the loop verifies: RUMlogNG
            // broadcasts the QSO back and the fan-out listener routes it to
            // the clouds.
        } catch {
            let scriptError = error as? RumlogScriptError
            let message = scriptError?.message ?? error.localizedDescription
            if scriptError?.code == -1743 {
                // Missing Automation permission (TCC) — keep records pending
                // so the retry timer / manual retrigger can send them once
                // granted.
                BridgeLog.shared.error("\(logPrefix): Automation permission missing; \(records.count) record(s) stay pending.")
                endState = .awaitingPermission
            } else {
                BridgeLog.shared.error("\(logPrefix) failed: \(message)")
                store.markFailed(records)
                endState = .error(message)
                emitCounts()
            }
        }
    }

    /// Sends records queued during the in-flight import. Chained via
    /// runIngest's defer; the flag reset terminates the chain.
    private func drainQueuedArrivals() {
        guard isRunning, !isImporting, isChannelActive(), hasQueuedArrivals else { return }
        hasQueuedArrivals = false
        let pending = store.pending.map(\.record)
        guard !pending.isEmpty else { return }
        Task { @MainActor in await runIngest(pending) }
    }

    // MARK: - Retry

    private func startRetryTimer() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: Self.retryInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.retryPending() }
        }
    }

    /// The retry timer re-offers pending records; failed records wait for
    /// the manual retrigger (same semantics as the fan-out route).
    /// Internal (not private) so the gate tests can drive it directly —
    /// the 15 s timer is too slow for unit tests.
    func retryPending() {
        guard isRunning, !isImporting, isChannelActive() else { return }
        let pending = store.pending
        guard !pending.isEmpty else { return }
        guard isRumlogRunning() else { return } // state stays rumlogNotRunning
        Task { @MainActor in await runIngest(pending.map(\.record)) }
    }

    // MARK: - Counts

    private func emitCounts() {
        onCountsChange?(store.pendingCount, store.importedCount, store.failedCount, store.entries)
    }
}

extension Notification.Name {
    static let udpIngestManualRetry = Notification.Name("udpIngestManualRetry")
    static let udpIngestReset = Notification.Name("udpIngestReset")
    static let fileIngestManualRetry = Notification.Name("fileIngestManualRetry")
    static let fileIngestReset = Notification.Name("fileIngestReset")
}
