import Foundation

/// Hub of the fan-out route (design doc): receives QSOs from the N1MM UDP
/// channel, dedupes them in the per-route store and hands pending records to
/// the enabled cloud TX targets (qrz.com, clublog) registered in the target
/// registry. Edits and deletes broadcast by the source logger are mirrored:
/// a replacement re-uploads the record (replace semantics update the entry
/// in place; Club Log gets the edited QSO as a fresh INSERT in phase 1), a
/// deletion removes it from targets that support delete mirroring and keeps
/// others consistent by marking pending uploads deleted.
///
/// Loop protection is structural: this engine has no path to
/// `RumlogNGIngest`. A QSO that is not already logged in RUMlogNG cannot be
/// uploaded, because the UDP broadcast itself is the proof-of-log trigger.
@MainActor
final class FanoutEngine {

    enum FanoutState {
        case disabled, listening, failed(String)
    }

    var onStateChange: ((FanoutState) -> Void)?
    /// Emitted after store mutations: (received, per-target upload counts
    /// keyed by target ID, entries).
    var onCountsChange: ((_ received: Int,
                          _ counts: [String: TargetCounts],
                          _ entries: [FanoutEntry]) -> Void)?
    /// Emitted when a target's auth gate flips (an auth failure sets it, a
    /// settings change clears it).
    var onTargetAuthHalt: ((_ targetID: String, _ halted: Bool) -> Void)?
    /// Injected conflict gate: returns a reason while a rival uploader
    /// (QSO Upload Utility) is running, nil otherwise. Injected by the
    /// AppDelegate — keeps Core free of AppKit and the gate testable.
    var conflictGate: (() -> String?)?

    /// One registered cloud TX target (design doc "Target-Registry statt
    /// Hand-Paare"): identity, the channel, the enablement gate and the
    /// per-target runtime state. A new target joins the engine as one
    /// registry entry — offers, gates, event dispatch and retry run
    /// generically over the list, not as hand-written per-target pairs
    /// (the 23.12.2026 review bug — offers only reaching QRZ — was born
    /// from exactly those pairs).
    @MainActor
    final class FanoutTarget {
        let id: String
        /// Log-line prefix ("QRZ", "Clublog").
        let displayName: String
        let tx: CloudTXChannel
        /// Reads the target's opt-in from the current settings.
        let isEnabled: (AppSettings) -> Bool
        /// Delete mirroring capability (qrz.com today; Club Log phase 2).
        let supportsDeletes: Bool
        /// Credential name for gate/halt messages ("API key", "API token").
        let credentialsLabel: String

        /// Set when the target reports an auth problem; uploads halt until
        /// the next settings change.
        var authHalted = false
        /// Last reported reason why pending records are not being offered;
        /// keeps the gate log line from repeating on every received QSO.
        var lastGateMessage: String?
        /// Retry backoff for this target: 60 s start, doubled up to 15 min,
        /// reset on success — per target, so one target's 429 does not
        /// delay another.
        var retryDelay: TimeInterval
        /// Next scheduled retry deadline (nil = none scheduled).
        var nextRetryAt: Date?
        /// Deletions of uploaded records waiting for the debounce window /
        /// retry. The store keeps status `uploaded` until the target
        /// confirms the removal — it stays truthful while the delete is
        /// in flight.
        var pendingDeletes: [AdifRecord] = []
        var pendingDeleteKeys: Set<String> = []

        init(id: String, displayName: String, tx: CloudTXChannel,
             isEnabled: @escaping (AppSettings) -> Bool, supportsDeletes: Bool,
             credentialsLabel: String, retryDelay: TimeInterval) {
            self.id = id
            self.displayName = displayName
            self.tx = tx
            self.isEnabled = isEnabled
            self.supportsDeletes = supportsDeletes
            self.credentialsLabel = credentialsLabel
            self.retryDelay = retryDelay
        }
    }

    /// Retry backoff: 60 s start, doubled up to 15 min, reset on success.
    private static let retryMin: TimeInterval = 60
    private static let retryMax: TimeInterval = 900
    /// Deletions wait briefly before reaching the TX channel: RUMlogNG
    /// broadcasts an edit as the pair <contactdelete> + <contactreplace>, and
    /// a following replacement cancels the delete (the replacement INSERT
    /// updates the target's entry in place, keeping its logid).
    private static let deleteDebounce: TimeInterval = 2

    private let channel: UdpBroadcastChannel
    private var targets: [FanoutTarget]
    private var store: FanoutStore
    private var isRunning = false
    private var retryTimer: Timer?
    private var deleteDebounceTimer: Timer?

    /// Targets are injectable so engine tests register fake targets without
    /// touching the Keychain or the network.
    init(store: FanoutStore? = nil, channel: UdpBroadcastChannel? = nil,
         targets: [FanoutTarget]? = nil) {
        self.store = store ?? FanoutStore()
        self.channel = channel ?? UdpBroadcastChannel.n1mmFanoutListener()
        self.targets = targets ?? [
            FanoutTarget(id: "qrz", displayName: "QRZ", tx: QrzLogbookTX(),
                         isEnabled: { $0.qrzEnabled }, supportsDeletes: true,
                         credentialsLabel: "API key", retryDelay: FanoutEngine.retryMin),
            FanoutTarget(id: "clublog", displayName: "Clublog", tx: ClubLogTX(),
                         isEnabled: { $0.clublogEnabled }, supportsDeletes: true,
                         credentialsLabel: "API token", retryDelay: FanoutEngine.retryMin),
        ]
        self.channel.onRecords = { [weak self] records, kind in
            self?.handleRecords(records, sourceFormat: UdpIngestEngine.formatLabel(for: kind),
                                channel: "N1MM UDP")
        }
        self.channel.onReplacements = { [weak self] records in self?.handleReplacements(records) }
        self.channel.onDeletions = { [weak self] deletions in self?.handleDeletions(deletions) }
        self.channel.onStateChange = { [weak self] state in self?.handleChannelState(state) }
        for target in self.targets {
            configure(target)
        }
        observeClearHistory()
        observeSettingsChange()
    }

    /// Wires the target's channel hooks. The closures capture only the
    /// target's id (not the instance), so they never form a retain cycle
    /// with the channel.
    private func configure(_ target: FanoutTarget) {
        let id = target.id
        target.tx.shouldUpload = { [weak self] record in
            self?.store.uploadStatus(of: record, tx: id) == .pending
        }
        target.tx.remoteIDProvider = { [weak self] record in
            self?.store.remoteID(of: record, tx: id)
        }
        target.tx.onEvent = { [weak self] event in
            self?.handleTXEvent(event, targetID: id)
        }
    }

    private var targetIDs: [String] {
        targets.map(\.id)
    }

    /// Option B (26.12.2026): per-target upload states exist only for
    /// ENABLED targets — a disabled target's queue stays empty; enabling
    /// it backfills via ensureTargets (the Deleted-Guard keeps deleted
    /// QSOs deleted).
    private var enabledTargetIDs: [String] {
        let settings = SettingsStore.shared.settings
        return targets.filter { $0.isEnabled(settings) }.map(\.id)
    }

    func start() {
        isRunning = true
        BridgeLog.shared.info("Fan-out engine starting.")
        applySettings()
        emitCounts()
    }

    func stop() {
        isRunning = false
        BridgeLog.shared.info("Fan-out engine stopping.")
        channel.stop()
        retryTimer?.invalidate()
        retryTimer = nil
        deleteDebounceTimer?.invalidate()
        deleteDebounceTimer = nil
        for target in targets {
            target.nextRetryAt = nil
            target.pendingDeletes.removeAll()
            target.pendingDeleteKeys.removeAll()
            target.tx.reset()
        }
        // Debounced persistence: nothing may be lost on teardown.
        store.flushNow()
    }

    // MARK: - Pipeline

    /// Role dispatch entry (UDP In, mode Routing): records from the UDP In
    /// listener flow into the same hub — the shared fanout.json dedupe
    /// collapses doubles from the parallel paths. `sourceFormat` carries the
    /// sniffed wire format (the History column).
    func handleRecords(_ records: [AdifRecord], sourceFormat: String? = nil,
                       channel: String? = nil) {
        // Option B (26.12.2026): only enabled targets get upload states —
        // a disabled target's queue stays empty; enabling it backfills via
        // ensureTargets. The entry itself is always kept (the dedupe
        // memory and the backfill anchor).
        let enabled = enabledTargetIDs
        let fresh = store.add(records, txTargets: enabled, sourceFormat: sourceFormat,
                              sourceChannel: channel)
        if !fresh.isEmpty {
            if enabled.isEmpty {
                BridgeLog.shared.info("Fan-out: \(fresh.count) new QSO(s) received; no enabled cloud target — nothing queued (backfill on enable).")
            } else {
                BridgeLog.shared.info("Fan-out: \(fresh.count) new QSO(s) received; pending upload for \(enabled.joined(separator: ", ")).")
            }
        }
        offerPendingToAllTargets()
        emitCounts()
    }

    /// File-In Compare delta import (design doc "Upload-Invariante"):
    /// the confirmed follow-up to the dry run. Adds the file's records
    /// to the shared store (no blanket pending states) and seeds the
    /// per-target states from the dry-run verdicts — only provably
    /// missing QSOs go pending; targets that were not part of the
    /// check are marked skipped and receive nothing.
    func importFileInDelta(records: [AdifRecord], report: FileInDryRunEngine.Report,
                           sourceFormat: String?) {
        guard !records.isEmpty else { return }
        // The fresh-records result is deliberately unused here: the delta
        // import seeds per-target states from the dry-run verdicts below,
        // not from the add's blanket pending initialization.
        _ = store.add(records, txTargets: [], sourceFormat: sourceFormat,
                      sourceChannel: "File In")
        var verdicts: [String: [String: Presence]] = [:]
        for entry in report.entries {
            verdicts[entry.targetID, default: [:]][entry.record.dedupeKey] = entry.presence
        }
        store.applyPresenceVerdicts(verdicts, records: records, allTargets: targetIDs)
        let missing = Set(report.entries.filter { $0.presence == .missing }
            .map { $0.record.dedupeKey })
        BridgeLog.shared.info("File In: importing \(missing.count) missing QSO(s) — only what the logbook check proved missing.")
        offerPendingToAllTargets()
        emitCounts()
    }

    /// Edited contacts (N1MM `<contactreplace>`): update the known entry and
    /// requeue it for upload. A replacement the store does not know (the
    /// original broadcast was missed) is treated as a new QSO.
    private func handleReplacements(_ records: [AdifRecord]) {
        var unknown: [AdifRecord] = []
        for record in records {
            if let old = store.applyReplaceIfKnown(record, txTargets: targetIDs) {
                cancelPendingDelete(for: old)
                BridgeLog.shared.info("Fan-out: contact edit for \(record.call) requeued for upload (replace semantics update in place).")
            } else {
                unknown.append(record)
            }
        }
        if !unknown.isEmpty {
            handleRecords(unknown)
        } else {
            // Pure edits: nothing else would trigger the upload, so offer the
            // requeued records here (handleRecords only covers the unknown path).
            offerPendingToAllTargets()
        }
        emitCounts()
    }

    /// Deletion broadcasts: pending/failed entries are simply marked deleted
    /// (nothing reached the target yet); uploaded records are removed from
    /// targets that support delete mirroring. The store matches by GUID
    /// first, then by call + exact contact time (revision of the
    /// 2026-12-15 GUID-only decision: RUMlogNG sends no GUID in
    /// `<contactdelete>`, so strict GUID-only matching blocked live
    /// deletes); any deletion the store has no matching entry for is
    /// ignored — the bridge never deletes records it has not seen itself.
    private func handleDeletions(_ deletions: [ContactDeletion]) {
        for deletion in deletions {
            guard let index = store.entryIndex(matching: deletion) else {
                BridgeLog.shared.info("Fan-out: delete broadcast for \(deletion.call) has no matching entry; ignored.")
                continue
            }
            let record = store.entries[index].record
            for target in targets {
                switch store.entries[index].uploadState(for: target.id)?.status {
                case .uploaded:
                    if target.supportsDeletes {
                        BridgeLog.shared.info("Fan-out: contact deleted in the source logger; removing \(record.call) from \(target.displayName).")
                        enqueueDelete(record, for: target)
                    } else {
                        // INSERT-only phase: the API cannot remove it — it
                        // stays uploaded and the limitation is logged.
                        BridgeLog.shared.info("\(target.displayName): \(record.call) was already uploaded; removal is not supported in this phase.")
                    }
                case .pending:
                    store.markDeleted(record, tx: target.id)
                    BridgeLog.shared.info("Fan-out: contact deleted before upload; \(record.call) marked deleted (\(target.displayName)).")
                case .failed, .skipped, .none:
                    store.markDeleted(record, tx: target.id)
                    BridgeLog.shared.info("Fan-out: contact deleted; \(record.call) marked deleted (\(target.displayName)).")
                case .deleted:
                    break
                }
            }
        }
        emitCounts()
    }

    // MARK: - Offers and gates

    /// Universal offer trigger: every target gets its pending records.
    /// One call per trigger point — a new target joins the registry, not
    /// the call sites (review fix 23.12.2026: the clublog offer was missing
    /// from handleRecords/handleReplacements).
    /// One enabled cloud target as the File-In dry run sees it: the TX
    /// instance when the channel has the presence-check capability, nil
    /// otherwise (Club Log until its query endpoint lands).
    struct PresenceTarget {
        let id: String
        let name: String
        let tx: PresenceCheckingTX?
    }

    /// The enabled cloud targets for the File-In dry run, in registry
    /// order. The opt-in gate is the same isEnabled the upload path
    /// uses — a disabled target is never queried (no Keychain prompt
    /// for a switched-off target).
    func presenceTargets(_ settings: AppSettings) -> [PresenceTarget] {
        targets
            .filter { $0.isEnabled(settings) }
            .map { PresenceTarget(id: $0.id, name: $0.displayName,
                                  tx: $0.tx as? PresenceCheckingTX) }
    }

    /// The enable-confirmation's count (the Settings dialogs ask before
    /// the backfill runs).
    func pendingBackfillCount(for tx: String) -> Int {
        store.pendingBackfillCount(for: tx)
    }

    /// The "Retry failed" action (the fan-out history): failed records of
    /// every enabled, non-halted target go back to pending and are
    /// re-offered. A retry repeats the upload AS STORED — a wrong
    /// STATION_CALLSIGN fails again (the correction path is Forget +
    /// re-import).
    func retryFailedUploads() {
        let settings = SettingsStore.shared.settings
        for target in targets {
            guard target.isEnabled(settings), !target.authHalted else { continue }
            let failed = store.failedRecords(for: target.id)
            guard !failed.isEmpty else { continue }
            for record in failed {
                store.markPending(record, tx: target.id)
            }
            BridgeLog.shared.info("\(target.displayName): \(failed.count) failed QSO(s) requeued for upload.")
            offerPending(to: target)
        }
    }

    /// The "Forget" context action (the fan-out history): removes the
    /// entry and its dedupe key — a corrected re-import re-adds the QSO
    /// fresh; a re-broadcast re-uploads it (QRZ REPLACE makes that
    /// idempotent).
    func forgetEntry(dedupeKey: String) {
        store.forget(dedupeKey: dedupeKey)
        emitCounts()
        BridgeLog.shared.info("Fan-out: entry forgotten (\(dedupeKey.prefix(24))…) — a corrected re-import starts fresh.")
    }

    private func offerPendingToAllTargets() {
        for target in targets {
            offerPending(to: target)
        }
    }

    /// Hands currently pending records to the target's channel when the
    /// target is enabled and not halted by an auth failure.
    private func offerPending(to target: FanoutTarget) {
        guard isRunning else { return }
        let pending = store.pendingRecords(for: target.id)
        guard !pending.isEmpty else { return }
        let settings = SettingsStore.shared.settings
        if !target.isEnabled(settings) {
            reportGate(target, "disabled in settings", pending: pending.count)
            return
        }
        if let conflict = conflictGate?() {
            reportGate(target, conflict, pending: pending.count)
            return
        }
        if target.authHalted {
            reportGate(target, "waiting for a valid \(target.credentialsLabel)", pending: pending.count)
            return
        }
        target.lastGateMessage = nil
        BridgeLog.shared.info("\(target.displayName): offering \(pending.count) pending QSO(s) for upload.")
        do {
            try target.tx.send(pending)
        } catch {
            BridgeLog.shared.error("\(target.displayName) queueing failed: \(error.localizedDescription)")
        }
    }

    private func reportGate(_ target: FanoutTarget, _ reason: String, pending: Int) {
        let message = "\(target.displayName) upload waiting (\(reason)): \(pending) pending"
        guard message != target.lastGateMessage else { return }
        target.lastGateMessage = message
        BridgeLog.shared.info(message)
    }

    // MARK: - Delete mirroring

    /// Vouches a deletion of an uploaded record; the debounce window gives a
    /// following replacement the chance to supersede it.
    private func enqueueDelete(_ record: AdifRecord, for target: FanoutTarget) {
        guard !target.pendingDeleteKeys.contains(record.dedupeKey) else { return }
        target.pendingDeleteKeys.insert(record.dedupeKey)
        target.pendingDeletes.append(record)
        deleteDebounceTimer?.invalidate()
        deleteDebounceTimer = Timer.scheduledTimer(
            withTimeInterval: FanoutEngine.deleteDebounce, repeats: false
        ) { [weak self] _ in
            Task { @MainActor in self?.offerPendingDeletes() }
        }
    }

    /// A replacement supersedes the delete of the same (old) record.
    private func cancelPendingDelete(for oldRecord: AdifRecord) {
        let keys: Set<String> = [oldRecord.dedupeKey]
        for target in targets where target.supportsDeletes {
            guard target.pendingDeleteKeys.remove(oldRecord.dedupeKey) != nil else { continue }
            target.pendingDeletes.removeAll { $0.dedupeKey == oldRecord.dedupeKey }
            if let deleteTX = target.tx as? DeleteMirroringTX {
                deleteTX.cancelDeletes(keys: keys)
            }
            BridgeLog.shared.info("Fan-out: superseded delete for \(oldRecord.call) cancelled (the edit replaces in place).")
        }
    }

    /// Offers queued deletions to every delete-capable target.
    private func offerPendingDeletes() {
        for target in targets {
            offerDeletes(to: target)
        }
    }

    private func offerDeletes(to target: FanoutTarget) {
        guard isRunning, target.supportsDeletes, !target.pendingDeletes.isEmpty else { return }
        let settings = SettingsStore.shared.settings
        guard target.isEnabled(settings), !target.authHalted else {
            BridgeLog.shared.info("\(target.displayName) delete waiting (disabled or missing \(target.credentialsLabel)): \(target.pendingDeletes.count) queued.")
            return
        }
        if let conflict = conflictGate?() {
            BridgeLog.shared.info("\(target.displayName) delete waiting (\(conflict)): \(target.pendingDeletes.count) queued.")
            return
        }
        guard let deleteTX = target.tx as? DeleteMirroringTX else { return }
        do {
            try deleteTX.sendDeletes(target.pendingDeletes)
        } catch {
            BridgeLog.shared.error("\(target.displayName) delete queueing failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Event dispatch

    /// Generic upload outcome handling for one target (design doc
    /// "Target-Registry"): store mutations, retry backoff (per target),
    /// auth gates and delete bookkeeping run identically for every
    /// registered target.
    private func handleTXEvent(_ event: TXUploadEvent, targetID: String) {
        guard let target = targets.first(where: { $0.id == targetID }) else { return }
        target.lastGateMessage = nil
        switch event {
        case .uploaded(let record, let detail, let remoteID):
            store.markUploaded(record, tx: target.id, remoteID: remoteID)
            target.retryDelay = FanoutEngine.retryMin
            BridgeLog.shared.info("\(target.displayName): \(record.call) uploaded\(detail.map { " (\($0))" } ?? "").")
            // A delete may have arrived while the insert was in flight.
            if target.pendingDeleteKeys.contains(record.dedupeKey) {
                offerDeletes(to: target)
            }
        case .retryableFailure(let record, let message, let retryAfter):
            store.markRetryableFailure(record, tx: target.id, error: message)
            let effectiveDelay = max(target.retryDelay, retryAfter ?? 0)
            BridgeLog.shared.error("\(target.displayName) upload failed, retrying in \(Int(effectiveDelay)) s: \(message) [\(record.call)]")
            scheduleRetry(for: target, after: effectiveDelay)
            target.retryDelay = min(target.retryDelay * 2, FanoutEngine.retryMax)
        case .recordFailed(let record, let message):
            store.markFailed(record, tx: target.id, error: message)
            BridgeLog.shared.error("\(target.displayName) upload failed: \(message) [\(record.call)]")
        case .authHalt(let message):
            setAuthHalted(true, for: target)
            target.tx.reset()
            BridgeLog.shared.error("\(target.displayName) uploads halted — check the \(target.credentialsLabel) in Settings: \(message)")
        case .banned(let message):
            // The target closed the connection for a massive limit
            // violation — no retry, no new connection (API rules). Halted
            // like an auth problem until the next settings change; the
            // UI's "auth hold" wording is a known simplification — the
            // log line carries the real reason.
            setAuthHalted(true, for: target)
            target.tx.reset()
            BridgeLog.shared.error("\(target.displayName) uploads halted (rate-limit violation): \(message)")
        case .deleted(let record):
            target.pendingDeleteKeys.remove(record.dedupeKey)
            target.pendingDeletes.removeAll { $0.dedupeKey == record.dedupeKey }
            store.markDeleted(record, tx: target.id)
            target.retryDelay = FanoutEngine.retryMin
            BridgeLog.shared.info("\(target.displayName): \(record.call) removed.")
        case .deleteRetryable(let record, let message, let retryAfter):
            let effectiveDelay = max(target.retryDelay, retryAfter ?? 0)
            BridgeLog.shared.error("\(target.displayName) delete failed, retrying in \(Int(effectiveDelay)) s: \(message) [\(record.call)]")
            scheduleRetry(for: target, after: effectiveDelay)
            target.retryDelay = min(target.retryDelay * 2, FanoutEngine.retryMax)
        case .deleteFailed(let record, let message):
            target.pendingDeleteKeys.remove(record.dedupeKey)
            target.pendingDeletes.removeAll { $0.dedupeKey == record.dedupeKey }
            BridgeLog.shared.error("\(target.displayName) delete failed permanently (record still uploaded): \(message) [\(record.call)]")
        }
        emitCounts()
    }

    // MARK: - Retry scheduling (per target, one shared timer)

    /// Schedules a retry for one target, keeping an earlier deadline if one
    /// exists; the shared timer fires at the earliest pending deadline.
    private func scheduleRetry(for target: FanoutTarget, after delay: TimeInterval) {
        let deadline = Date().addingTimeInterval(delay)
        if target.nextRetryAt == nil || deadline < target.nextRetryAt! {
            target.nextRetryAt = deadline
        }
        replanRetryTimer()
    }

    /// (Re)plans the single retry timer on the earliest target deadline.
    private func replanRetryTimer() {
        retryTimer?.invalidate()
        guard let next = targets.compactMap(\.nextRetryAt).min() else {
            retryTimer = nil
            return
        }
        let interval = max(0.1, next.timeIntervalSinceNow)
        retryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.fireRetryTimer() }
        }
    }

    /// Fires due target retries and re-plans the timer for later deadlines.
    private func fireRetryTimer() {
        let now = Date()
        for target in targets where (target.nextRetryAt ?? .distantFuture) <= now {
            target.nextRetryAt = nil
            offerPending(to: target)
            offerDeletes(to: target)
        }
        replanRetryTimer()
    }

    // MARK: - History

    /// Clears the complete fan-out history (UI "Reset all…"): entries of
    /// every upload state and the dedupe memory. A re-broadcast re-adds.
    /// Also clears the per-target halt latches: the auth hold was about
    /// the queued work — clearing the queue clears the hold (the red
    /// channel dots recovered without a restart; finding 31.12.2026).
    func clearHistory() {
        let removed = store.clearAll()
        for target in targets {
            target.pendingDeletes.removeAll()
            target.pendingDeleteKeys.removeAll()
            target.tx.reset()
            setAuthHalted(false, for: target)
            target.lastGateMessage = nil
            target.nextRetryAt = nil
        }
        BridgeLog.shared.info("Fan-out history cleared: \(removed) entr\(removed == 1 ? "y" : "ies") removed; dedupe memory cleared; auth holds released.")
        emitCounts()
    }

    private func observeClearHistory() {
        NotificationCenter.default.addObserver(
            forName: .clearFanoutHistory, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.clearHistory() }
        }
    }

    private func handleChannelState(_ state: UdpBroadcastChannel.State) {
        switch state {
        case .listening:
            onStateChange?(.listening)
        case .disabled:
            onStateChange?(.disabled)
        case .failed(let message):
            onStateChange?(.failed(message))
        }
    }

    // MARK: - Settings

    /// Reacts to settings changes: enables/disables the listener, applies a
    /// changed port.
    private func observeSettingsChange() {
        NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applySettings() }
        }
    }

    /// Applies the current settings to the targets (enable gates, backfill,
    /// prune). Internal for unit tests — the enable/disable semantics are
    /// core behavior (Option B).
    func applySettings() {
        guard isRunning else { return }
        let settings = SettingsStore.shared.settings
        if settings.udpEnabled {
            // The channel applies port changes and enable/disable itself
            // (it observes .settingsChanged); start() is idempotent.
            channel.start()
        } else {
            channel.stop()
            onStateChange?(.disabled)
        }
        // Per target: a settings change clears an auth halt (the user may
        // have fixed the credentials). Enabled -> backfill upload states
        // for records received before the target existed, then offer
        // pending records and queued deletions; disabled -> drop queued
        // work and clear the target's retry deadline.
        for target in targets {
            setAuthHalted(false, for: target)
            if target.isEnabled(settings) {
                let backfilled = store.ensureTargets([target.id])
                if backfilled > 0 {
                    BridgeLog.shared.info("\(target.displayName) enabled: \(backfilled) earlier QSO(s) queued for upload.")
                }
                offerPending(to: target)
                offerDeletes(to: target)
            } else {
                // Option B (26.12.2026): a disabled target tracks nothing —
                // its pending/failed states are pruned; enabling backfills
                // them (final and skipped states survive).
                store.pruneTransientStates(for: target.id)
                target.nextRetryAt = nil
                target.tx.reset()
                replanRetryTimer()
            }
        }
        emitCounts()
    }

    /// Auth gate with change detection so the status model is only
    /// touched when the halt state actually flips.
    private func setAuthHalted(_ halted: Bool, for target: FanoutTarget) {
        guard target.authHalted != halted else { return }
        target.authHalted = halted
        onTargetAuthHalt?(target.id, halted)
    }

    /// Conflict cleared (QSO Upload Utility quit): re-offer everything
    /// that piled up while the rival uploader was running. Wired to the
    /// monitor's onRunningChange by the AppDelegate.
    func conflictCleared() {
        guard isRunning else { return }
        offerPendingToAllTargets()
        offerPendingDeletes()
    }

    // MARK: - Counts

    /// Per-target upload counters handed to the status model (the UDP row
    /// aggregates across active targets; the TX rows show their own target).
    struct TargetCounts {
        var pending = 0
        var uploaded = 0
        var failed = 0
        var deleted = 0
        var skipped = 0
    }

    /// History tail handed to the UI: renders stay bounded no matter how
    /// long the history grows (review C-15). The received count keeps
    /// spanning all entries.
    private static let historyTailLimit = 200

    private func counts(for tx: String) -> TargetCounts {
        TargetCounts(pending: store.pendingCount(for: tx),
                     uploaded: store.uploadedCount(for: tx),
                     failed: store.failedCount(for: tx),
                     deleted: store.deletedCount(for: tx),
                     skipped: store.skippedCount(for: tx))
    }

    private func emitCounts() {
        var perTarget: [String: TargetCounts] = [:]
        for target in targets {
            perTarget[target.id] = counts(for: target.id)
        }
        onCountsChange?(store.entries.count, perTarget,
                        Array(store.entries.suffix(Self.historyTailLimit)))
    }
}

extension Notification.Name {
    static let clearFanoutHistory = Notification.Name("clearFanoutHistory")
}
