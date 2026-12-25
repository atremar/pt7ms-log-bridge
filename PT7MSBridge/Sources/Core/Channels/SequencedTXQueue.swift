import Foundation

/// Shared sequential operation queue for cloud TX channels (design doc
/// "Gemeinsame Cloud-TX-Bausteine"): enqueue with dedupe keys and an
/// optional per-record gate, one drain task, pacing between operations,
/// halt semantics (a failed credential check clears the queue and
/// reports an auth-style halt), cancel and reset. Channel-agnostic —
/// the channel supplies one async performer per record and receives
/// outcomes via its event callback.
///
/// The queue is deliberately NOT persistent: the fan-out store is the
/// truth (records stay pending there); this queue is only the
/// in-flight buffer between the engine's offer and the HTTP call.
@MainActor
final class SequencedTXQueue {

    /// What one queued operation resolves to.
    enum Step {
        /// Report the event, keep draining (pacing between operations).
        case performed(TXUploadEvent)
        /// Credential/selection failure: clear the queue, report the
        /// halt event, stop the drain. Records stay pending in the
        /// store and are re-offered after the next settings change.
        case halted(String)
        /// Skip this record (e.g. the store no longer considers it
        /// pending) — continue with the next one, no pacing needed.
        case skipped
        /// A batch operation finished without an event (e.g. the File-In
        /// dry run) — keep pacing like a performed step.
        case completed
    }

    /// Called for every operation outcome; the channel wires this to
    /// its own `onEvent` (the engine hooks in there).
    var onEvent: ((TXUploadEvent) -> Void)?

    private enum Operation {
        /// One record's operation (upload, delete).
        case record(AdifRecord, gate: ((AdifRecord) -> Bool)?,
                    perform: (AdifRecord) async -> Step)
        /// One batch operation with no record of its own (the File-In
        /// dry run) — runs in sequence with the record operations.
        case batch(perform: () async -> Step)
    }

    private var queue: [Operation] = []
    private var queuedKeys: Set<String> = []
    private var isDraining = false
    private let pacingNanoseconds: UInt64

    /// - Parameter pacing: delay between two operations in seconds;
    ///   unit tests pass 0.
    init(pacing: TimeInterval) {
        pacingNanoseconds = UInt64(max(0, pacing) * 1_000_000_000)
    }

    /// Enqueues records not already queued. The gate filters each
    /// record at enqueue time AND again at drain time — the store state
    /// may have changed while the record sat in the queue (e.g. the
    /// source logger deleted the QSO before the upload).
    func enqueue(records: [AdifRecord], gate: ((AdifRecord) -> Bool)?,
                 perform: @escaping (AdifRecord) async -> Step) {
        for record in records {
            guard !queuedKeys.contains(record.dedupeKey) else { continue }
            if let gate, !gate(record) { continue }
            queue.append(.record(record, gate: gate, perform: perform))
            queuedKeys.insert(record.dedupeKey)
        }
        drainIfNeeded()
    }

    /// Enqueues one batch operation (no record of its own — e.g. the
    /// File-In dry run): it runs in sequence with the record operations,
    /// pacing included, and reports no per-record event.
    func enqueueBatch(perform: @escaping () async -> Step) {
        queue.append(.batch(perform: perform))
        drainIfNeeded()
    }

    /// Removes queued (not yet started) operations for the given record
    /// keys — an edit's replacement supersedes a preceding delete.
    /// Gated operations with those keys are dropped too; they would be
    /// filtered by the drain-time gate anyway. Returns the number of
    /// cancelled operations.
    @discardableResult
    func cancelOperations(matching keys: Set<String>) -> Int {
        var cancelled = 0
        queue.removeAll { operation in
            guard case .record(let record, _, _) = operation,
                  keys.contains(record.dedupeKey) else { return false }
            queuedKeys.remove(record.dedupeKey)
            cancelled += 1
            return true
        }
        return cancelled
    }

    /// Drops queued work (settings change, auth halt). Store states are
    /// untouched — pending records stay pending and can be re-offered.
    func reset() {
        queue.removeAll()
        queuedKeys.removeAll()
    }

    // MARK: - Drain

    private func drainIfNeeded() {
        guard !isDraining, !queue.isEmpty else { return }
        isDraining = true
        Task { [weak self] in
            await self?.drainQueue()
        }
    }

    private func drainQueue() async {
        while !queue.isEmpty {
            let operation = queue.removeFirst()
            switch operation {
            case .record(let record, let gate, let perform):
                queuedKeys.remove(record.dedupeKey)
                // Re-check the gate at drain time: the store state may
                // have changed while the record was queued.
                if let gate, !gate(record) { continue }
                switch await perform(record) {
                case .performed(let event):
                    onEvent?(event)
                case .halted(let message):
                    queue.removeAll()
                    queuedKeys.removeAll()
                    onEvent?(.authHalt(message: message))
                    // Halt ends the drain; the engine re-offers after the
                    // next settings change.
                    isDraining = false
                    return
                case .skipped:
                    continue
                case .completed:
                    break
                }
            case .batch(let perform):
                switch await perform() {
                case .performed(let event):
                    onEvent?(event)
                case .halted(let message):
                    queue.removeAll()
                    queuedKeys.removeAll()
                    onEvent?(.authHalt(message: message))
                    isDraining = false
                    return
                case .skipped, .completed:
                    break
                }
            }
            guard !queue.isEmpty else { break }
            do {
                try await Task.sleep(nanoseconds: pacingNanoseconds)
            } catch {
                BridgeLog.shared.error("TX pacing interrupted: \(error.localizedDescription)")
            }
        }
        isDraining = false
        drainIfNeeded()  // records may have been enqueued while draining
    }
}
