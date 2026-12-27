import Foundation

/// Upload state of one fan-out record for one TX target
/// ("upload state per QSO+TX", design doc fan-out stage).
struct UploadState: Codable, Equatable {
    var tx: String
    var status: Status
    var attempts: Int
    var lastError: String?
    var updatedAt: Date?
    /// Server-side record ID at the target (Club Log qsoid), retained on
    /// upload for delete mirroring. Nil = not retained: QRZ by design
    /// (FETCH lookup at delete time), test-mode nulls, pre-phase-2 stock.
    var remoteID: String?

    enum Status: String, Codable {
        case pending, uploaded, failed, deleted
        /// Assessed but deliberately not uploaded (File-In Compare: a
        /// logbook that was not part of the check — it receives nothing
        /// from the file, now or via a later backfill).
        case skipped
    }

    enum CodingKeys: String, CodingKey {
        case tx, status, attempts, lastError, updatedAt, remoteID
    }

    init(tx: String, status: Status, attempts: Int,
         lastError: String? = nil, updatedAt: Date? = nil, remoteID: String? = nil) {
        self.tx = tx
        self.status = status
        self.attempts = attempts
        self.lastError = lastError
        self.updatedAt = updatedAt
        self.remoteID = remoteID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tx = try container.decode(String.self, forKey: .tx)
        status = try container.decode(Status.self, forKey: .status)
        attempts = try container.decode(Int.self, forKey: .attempts)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        // Pre-phase-2 files carry no remoteID — nil, not a decode error.
        remoteID = try container.decodeIfPresent(String.self, forKey: .remoteID)
    }
}

/// One QSO received on the fan-out route (RUMlogNG UDP broadcast) plus its
/// per-TX upload states.
struct FanoutEntry: Codable, Equatable {
    var record: AdifRecord
    var receivedAt: Date
    var uploads: [UploadState]
    /// The sniffed wire format of the datagram this record arrived in
    /// (N1MM / Envelope / ADIF); nil for entries from before the field.
    var sourceFormat: String? = nil
    /// The receiving channel ("N1MM UDP" / "UDP In" / "File In"); nil for
    /// entries from before the field. The format alone is ambiguous (the
    /// File-In ADIF vs the UDP-In raw ADIF).
    var sourceChannel: String? = nil

    func uploadState(for tx: String) -> UploadState? {
        uploads.first { $0.tx == tx }
    }
}

/// JSON-backed per-route store for the fan-out pipeline. Design doc:
/// dedupe and store are per route — this store never shares state with the
/// ingest Store. Records arrive already logged in RUMlogNG (the UDP broadcast
/// is the proof-of-log trigger), so it only tracks cloud-upload progress and
/// never drives a re-import.
///
/// Status lookups and count queries are O(1) (dedupe-key index map plus
/// incrementally maintained per-TX counters), and writes are coalesced
/// behind a debounced flush (review C-14).
final class FanoutStore: @unchecked Sendable {
    private(set) var knownKeys: Set<String> = []
    private(set) var entries: [FanoutEntry] = []
    /// dedupe key → entries index: O(1) status updates per record event
    /// instead of a linear full-record comparison.
    private var entryIndexByKey: [String: Int] = [:]
    /// Cached status counts per TX target, maintained on every mutation.
    private var txCounts: [String: TxCounts] = [:]

    struct TxCounts {
        var pending = 0
        var uploaded = 0
        var failed = 0
        var deleted = 0
        var skipped = 0

        mutating func add(_ status: UploadState.Status) {
            switch status {
            case .pending: pending += 1
            case .uploaded: uploaded += 1
            case .failed: failed += 1
            case .deleted: deleted += 1
            case .skipped: skipped += 1
            }
        }

        mutating func remove(_ status: UploadState.Status?) {
            guard let status else { return }
            switch status {
            case .pending: pending -= 1
            case .uploaded: uploaded -= 1
            case .failed: failed -= 1
            case .deleted: deleted -= 1
            case .skipped: skipped -= 1
            }
        }
    }

    private let fileURL: URL

    init(fileURL: URL? = nil, baseDirectory: URL? = nil) {
        let dir = baseDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PT7MS Bridge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? dir.appendingPathComponent("fanout.json")
        load()
    }

    /// Adds records not seen before; every configured TX target starts as
    /// pending. Returns the actually-new records. `sourceFormat` carries the
    /// sniffed wire format (the History column).
    func add(_ records: [AdifRecord], txTargets: [String],
             sourceFormat: String? = nil,
             sourceChannel: String? = nil) -> [AdifRecord] {
        var fresh: [AdifRecord] = []
        for r in records where !knownKeys.contains(r.dedupeKey) {
            knownKeys.insert(r.dedupeKey)
            entryIndexByKey[r.dedupeKey] = entries.count
            entries.append(FanoutEntry(
                record: r,
                receivedAt: Date(),
                uploads: txTargets.map {
                    UploadState(tx: $0, status: .pending, attempts: 0, lastError: nil, updatedAt: nil)
                },
                sourceFormat: sourceFormat,
                sourceChannel: sourceChannel
            ))
            for tx in txTargets {
                txCounts[tx, default: TxCounts()].pending += 1
            }
            fresh.append(r)
        }
        if !fresh.isEmpty { persist() }
        return fresh
    }

    /// Backfills upload states for targets a record was received before the
    /// target existed (e.g. clublog enabled after earlier QSOs — those
    /// entries carry no upload state for it). A record the source logger has
    /// deleted (any existing target state `deleted`) is backfilled as
    /// deleted too — it must never be uploaded to the new target. Returns
    /// the number of backfilled states.
    @discardableResult
    func ensureTargets(_ targets: [String]) -> Int {
        var backfilled = 0
        for index in entries.indices {
            let existing = Set(entries[index].uploads.map(\.tx))
            for tx in targets where !existing.contains(tx) {
                // The source logger removed this QSO: keep every target
                // consistent so a freshly enabled target does not resurrect it.
                let deleted = entries[index].uploads.contains { $0.status == .deleted }
                let state = UploadState(tx: tx, status: deleted ? .deleted : .pending,
                                        attempts: 0, lastError: nil, updatedAt: nil)
                entries[index].uploads.append(state)
                txCounts[tx, default: TxCounts()].add(state.status)
                backfilled += 1
            }
        }
        if backfilled > 0 { persist() }
        return backfilled
    }

    /// Option B (26.12.2026): a disabled target tracks nothing — its
    /// pending/failed states are removed so its queue reads zero while
    /// the target is off. Final states (uploaded/deleted) and the
    /// Compare's `skipped` marker survive; enabling backfills the removed
    /// states via `ensureTargets`. Returns the number of removed states.
    @discardableResult
    func pruneTransientStates(for tx: String) -> Int {
        var removed = 0
        for index in entries.indices {
            while let idx = entries[index].uploads.firstIndex(
                where: { $0.tx == tx && ($0.status == .pending || $0.status == .failed) }) {
                let status = entries[index].uploads[idx].status
                entries[index].uploads.remove(at: idx)
                switch status {
                case .pending: txCounts[tx]?.pending -= 1
                case .failed: txCounts[tx]?.failed -= 1
                default: break
                }
                removed += 1
            }
        }
        if removed > 0 { persist() }
        return removed
    }

    /// Option B follow-up: how many entries WOULD `ensureTargets` backfill
    /// for this target right now — entries without a state for it that
    /// would come back as pending (the Deleted-Guard backfills deleted
    /// entries as deleted; they never upload). The enable confirmation
    /// dialog counts these before the setting is written.
    func pendingBackfillCount(for tx: String) -> Int {
        entries.filter { entry in
            guard !entry.uploads.contains(where: { $0.tx == tx }) else { return false }
            return !entry.uploads.contains { $0.status == .deleted }
        }.count
    }

    /// File-In delta import (design doc "Upload-Invariante"): aligns the
    /// per-target upload states of the given records with the dry-run
    /// verdicts. A checked target gets the verdict state — present →
    /// uploaded (provably there, nothing to send), missing → pending
    /// (the delta import), notVerifiable → skipped (no upload without
    /// proof). A target without a verdict (not selected for the check)
    /// is marked skipped when it has no state yet — the file's QSOs must
    /// not reach it later through the enable backfill. Deleted entries
    /// are never resurrected; existing states of unchecked targets are
    /// left alone (a UDP-broadcast upload keeps its truthful state).
    func applyPresenceVerdicts(_ verdicts: [String: [String: Presence]],
                               records: [AdifRecord], allTargets: [String]) {
        for record in records {
            guard let entryIdx = entryIndexByKey[record.dedupeKey] else { continue }
            for tx in allTargets {
                // No resurrection: a QSO deleted in the source logger
                // stays deleted even when a stale file still has it.
                if entries[entryIdx].uploadState(for: tx)?.status == .deleted { continue }
                if let verdict = verdicts[tx]?[record.dedupeKey] {
                    switch verdict {
                    case .present: seedState(record, tx: tx, status: .uploaded)
                    case .missing: seedState(record, tx: tx, status: .pending)
                    case .notVerifiable: seedState(record, tx: tx, status: .skipped)
                    }
                } else if entries[entryIdx].uploadState(for: tx) == nil {
                    seedState(record, tx: tx, status: .skipped)
                }
            }
        }
        persist()
    }

    /// Sets a record's status for a target, creating the state when the
    /// target has none yet (File-In records enter the store without
    /// blanket pending states — only assessed targets get a state).
    private func seedState(_ record: AdifRecord, tx: String, status: UploadState.Status) {
        guard let entryIdx = entryIndexByKey[record.dedupeKey] else { return }
        if let uploadIdx = entries[entryIdx].uploads.firstIndex(where: { $0.tx == tx }) {
            let old = entries[entryIdx].uploads[uploadIdx].status
            guard old != status else { return }
            entries[entryIdx].uploads[uploadIdx].status = status
            entries[entryIdx].uploads[uploadIdx].updatedAt = Date()
            adjustCount(tx: tx, from: old, to: status)
        } else {
            entries[entryIdx].uploads.append(
                UploadState(tx: tx, status: status, attempts: 0))
            txCounts[tx, default: TxCounts()].add(status)
        }
    }

    func pendingCount(for tx: String) -> Int {
        txCounts[tx]?.pending ?? 0
    }

    /// Records still pending upload for a target, in arrival order — the
    /// retry pass pulls its work from here.
    func pendingRecords(for tx: String) -> [AdifRecord] {
        entries.filter { $0.uploadState(for: tx)?.status == .pending }.map(\.record)
    }

    /// Records whose last upload for a target failed — the "Retry failed"
    /// action requeues them.
    func failedRecords(for tx: String) -> [AdifRecord] {
        entries.filter { $0.uploadState(for: tx)?.status == .failed }.map(\.record)
    }

    /// The "Forget" context action: removes one entry and its dedupe key.
    /// A corrected re-import re-adds the QSO fresh; a re-broadcast
    /// re-uploads it (QRZ REPLACE makes that idempotent).
    func forget(dedupeKey: String) {
        guard let index = entryIndexByKey[dedupeKey] else { return }
        entries.remove(at: index)
        knownKeys.remove(dedupeKey)
        entryIndexByKey.removeValue(forKey: dedupeKey)
        rebuildDerivedState()
        persist()
    }

    /// Current upload status of one record for a target (nil if unknown).
    func uploadStatus(of record: AdifRecord, tx: String) -> UploadState.Status? {
        guard let idx = entryIndexByKey[record.dedupeKey] else { return nil }
        return entries[idx].uploadState(for: tx)?.status
    }

    func uploadedCount(for tx: String) -> Int {
        txCounts[tx]?.uploaded ?? 0
    }

    func failedCount(for tx: String) -> Int {
        txCounts[tx]?.failed ?? 0
    }

    func deletedCount(for tx: String) -> Int {
        txCounts[tx]?.deleted ?? 0
    }

    func skippedCount(for tx: String) -> Int {
        txCounts[tx]?.skipped ?? 0
    }

    // MARK: - Edits and deletes

    /// Finds the entry addressed by a deletion broadcast: by the sender's
    /// GUID (`APP_PT7MS_N1MMID`) when present, then by call
    /// (case-insensitive) + exact contact time. Revision of the 2026-12-15
    /// GUID-only decision: RUMlogNG sends no GUID in `<contactdelete>`
    /// (live evidence 2026-12-15), so without the fallback every real
    /// delete was ignored. Accepted residual risk, documented in the
    /// design doc: a forged LAN `<contactdelete>` with a guessed call +
    /// exact QSO time can address an entry — the bridge still only deletes
    /// records it has seen itself, and only with a known upload state.
    func entryIndex(matching deletion: ContactDeletion) -> Int? {
        if let id = deletion.n1mmID, !id.isEmpty,
           let byID = entries.firstIndex(where: { $0.record.rawFields["APP_PT7MS_N1MMID"] == id }) {
            return byID
        }
        return entries.firstIndex {
            $0.record.call.uppercased() == deletion.call.uppercased()
                && $0.record.qsoDate == deletion.qsoDate
                && $0.record.timeOn == deletion.timeOn
        }
    }

    /// Applies an edited contact (N1MM `<contactreplace>`): the entry matched
    /// by the record's N1MM GUID (fallback call + exact contact time) gets the
    /// new record and is requeued as pending, so the TX channel's replace
    /// semantics update the existing cloud entry in place. Returns the
    /// replaced (old) record, or nil when no known entry matches — the caller
    /// then treats the record as a new QSO.
    ///
    /// The call + time fallback is deliberate: RUMlogNG broadcasts no GUID,
    /// so a GUID-less replacement must not miss its entry — it would be
    /// uploaded as a duplicate instead of replacing in place. Deletion
    /// broadcasts match the same way.
    @discardableResult
    func applyReplaceIfKnown(_ record: AdifRecord, txTargets: [String]) -> AdifRecord? {
        var index: Int?
        if let id = record.rawFields["APP_PT7MS_N1MMID"], !id.isEmpty {
            index = entries.firstIndex { $0.record.rawFields["APP_PT7MS_N1MMID"] == id }
        }
        if index == nil {
            index = entries.firstIndex {
                $0.record.call.uppercased() == record.call.uppercased()
                    && $0.record.qsoDate == record.qsoDate
                    && $0.record.timeOn == record.timeOn
            }
        }
        guard let index else { return nil }
        let old = entries[index].record
        entries[index].record = record
        knownKeys.insert(record.dedupeKey)
        // The replacement carries a new dedupe key: the index map must
        // follow the record swap.
        entryIndexByKey.removeValue(forKey: old.dedupeKey)
        entryIndexByKey[record.dedupeKey] = index
        for uploadIdx in entries[index].uploads.indices
        where txTargets.contains(entries[index].uploads[uploadIdx].tx) {
            adjustCount(tx: entries[index].uploads[uploadIdx].tx,
                        from: entries[index].uploads[uploadIdx].status, to: .pending)
            entries[index].uploads[uploadIdx].status = .pending
            entries[index].uploads[uploadIdx].lastError = nil
            entries[index].uploads[uploadIdx].updatedAt = Date()
        }
        persist()
        return old
    }

    /// Removes the complete fan-out history — pending, uploaded and failed —
    /// and forgets all dedupe keys: a re-broadcast re-adds the record and
    /// uploads it again (qrz.com replaces its own duplicate). Returns the
    /// number of removed entries.
    @discardableResult
    func clearAll() -> Int {
        let removed = entries.count
        entries.removeAll()
        knownKeys.removeAll()
        entryIndexByKey.removeAll()
        txCounts.removeAll()
        if removed > 0 {
            // User-visible reset: durable immediately, not via the debounced flush.
            persist()
            flushNow()
        }
        return removed
    }

    func markUploaded(_ record: AdifRecord, tx: String, remoteID: String? = nil) {
        updateState(of: record, tx: tx) { state in
            state.status = .uploaded
            // Only a delivered ID is written — a nil (e.g. QRZ) never
            // clears a previously retained one.
            if let remoteID { state.remoteID = remoteID }
            state.lastError = nil
            state.updatedAt = Date()
        }
    }

    /// Server-side record ID retained for delete mirroring (nil if none).
    func remoteID(of record: AdifRecord, tx: String) -> String? {
        guard let idx = entryIndexByKey[record.dedupeKey] else { return nil }
        return entries[idx].uploadState(for: tx)?.remoteID
    }

    func markFailed(_ record: AdifRecord, tx: String, error: String) {
        updateState(of: record, tx: tx) { state in
            state.status = .failed
            state.attempts += 1
            state.lastError = error
            state.updatedAt = Date()
        }
    }

    /// Records a retryable failure: status stays pending (the retry timer
    /// re-offers it), attempts and lastError are tracked for visibility.
    func markRetryableFailure(_ record: AdifRecord, tx: String, error: String) {
        updateState(of: record, tx: tx) { state in
            state.status = .pending
            state.attempts += 1
            state.lastError = error
            state.updatedAt = Date()
        }
    }

    /// Requeues a failed upload for the next retry pass.
    func markPending(_ record: AdifRecord, tx: String) {
        updateState(of: record, tx: tx) { state in
            state.status = .pending
            state.updatedAt = Date()
        }
    }

    /// Marks a record as removed from the source logger and the cloud target.
    /// A pending record that is deleted before upload is skipped by the
    /// upload gate (`uploadStatus` no longer reports pending).
    func markDeleted(_ record: AdifRecord, tx: String) {
        updateState(of: record, tx: tx) { state in
            state.status = .deleted
            state.lastError = nil
            state.updatedAt = Date()
        }
    }

    /// Keeps the per-TX counters in sync with a status assignment.
    private func adjustCount(tx: String, from old: UploadState.Status, to new: UploadState.Status) {
        var counts = txCounts[tx] ?? TxCounts()
        counts.remove(old)
        counts.add(new)
        txCounts[tx] = counts
    }

    private func updateState(of record: AdifRecord, tx: String, _ mutate: (inout UploadState) -> Void) {
        guard let entryIdx = entryIndexByKey[record.dedupeKey],
              let uploadIdx = entries[entryIdx].uploads.firstIndex(where: { $0.tx == tx }) else { return }
        let oldStatus = entries[entryIdx].uploads[uploadIdx].status
        mutate(&entries[entryIdx].uploads[uploadIdx])
        adjustCount(tx: tx, from: oldStatus, to: entries[entryIdx].uploads[uploadIdx].status)
        persist()
    }

    // MARK: - Persistence

    private struct FanoutFile: Codable {
        var knownKeys: Set<String>
        var entries: [FanoutEntry]
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let file = try? JSONDecoder().decode(FanoutFile.self, from: data) {
            entries = file.entries
            // Union: entries are authoritative even if the key set ever drifts.
            knownKeys = file.knownKeys.union(file.entries.map(\.record.dedupeKey))
            rebuildDerivedState()
        }
    }

    /// Recomputes the index map and per-TX counters after loading.
    private func rebuildDerivedState() {
        entryIndexByKey = [:]
        txCounts = [:]
        for (idx, entry) in entries.enumerated() {
            entryIndexByKey[entry.record.dedupeKey] = idx
            for state in entry.uploads {
                txCounts[state.tx, default: TxCounts()].add(state.status)
            }
        }
    }

    // MARK: - Debounced persistence

    /// Debounce window for store writes: event bursts coalesce into one
    /// write instead of one full encode per mutation (review C-14).
    private static let persistDebounce: TimeInterval = 1.5
    private var isDirty = false
    private var persistTimer: Timer?

    /// Marks the store dirty and schedules a single coalesced flush.
    private func persist() {
        isDirty = true
        guard persistTimer == nil else { return }
        persistTimer = Timer.scheduledTimer(withTimeInterval: Self.persistDebounce, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.flushNow() }
        }
    }

    /// Synchronous write of pending mutations: teardown paths (engine stop /
    /// app termination) and user-visible resets must not lose state.
    func flushNow() {
        persistTimer?.invalidate()
        persistTimer = nil
        guard isDirty else { return }
        isDirty = false
        let file = FanoutFile(knownKeys: knownKeys, entries: entries)
        do {
            try JSONEncoder().encode(file).write(to: fileURL, options: .atomic)
        } catch {
            BridgeLog.shared.error("Failed to persist fan-out store: \(error.localizedDescription)")
        }
    }
}
