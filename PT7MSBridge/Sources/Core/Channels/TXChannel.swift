import Foundation

/// A sink for QSO records flowing OUT of the hub — ingest to RUMlogNG today,
/// cloud/file fan-out later. Each TX channel owns its delivery semantics
/// (sync/async, retry policy, per-record status); the hub only hands over
/// records and reacts to thrown errors. Not AnyObject-constrained:
/// stateless TX implementations may be structs.
@MainActor protocol TXChannel {
    var id: String { get }
    /// Sends one batch; throws on batch failure so records stay
    /// re-offerable via the hub's store.
    func send(_ records: [AdifRecord]) throws
}

/// Cloud TX channel contract (design doc "Gemeinsame Cloud-TX-Bausteine"):
/// the channel owns request building and response classification;
/// sequencing (queue, pacing, gates) lives in the shared SequencedTXQueue.
/// The fan-out engine registers channels via its target registry and
/// dispatches their TXUploadEvent outcomes generically.
@MainActor protocol CloudTXChannel: TXChannel, AnyObject {
    /// Operation outcomes; the engine wires this to its store.
    var onEvent: ((TXUploadEvent) -> Void)? { get set }
    /// Engine hook: records whose store state changed while queued are
    /// skipped instead of uploaded twice.
    var shouldUpload: ((AdifRecord) -> Bool)? { get set }
    /// Resolves the target's retained server-side record ID for delete
    /// mirroring (wired by the engine to the store). QRZ never consults
    /// it (FETCH lookup at delete time); Club Log uses it for
    /// DELETE /qso/{qsoid}.
    var remoteIDProvider: ((AdifRecord) -> String?)? { get set }
    /// Drops queued work (settings change, auth halt). Store states are
    /// untouched — pending records stay pending and can be re-offered.
    func reset()
}

/// Delete mirroring capability for cloud TX channels (qrz.com today;
/// Club Log phase 2). The engine offers deletions only to targets whose
/// channel conforms.
@MainActor protocol DeleteMirroringTX: CloudTXChannel {
    /// Queues delete operations; deletes bypass the pending-upload gate.
    func sendDeletes(_ records: [AdifRecord]) throws
    /// Removes queued (not yet started) delete operations for the given
    /// record keys. Returns the number of cancelled operations.
    @discardableResult
    func cancelDeletes(keys: Set<String>) -> Int
}

/// Outcome of one dry-run record lookup (File-In Compare, design doc
/// "Upload-Invariante").
enum Presence: Equatable {
    /// The exact match found the QSO in the target's logbook.
    case present
    /// A complete lookup view without a match: the QSO is not there.
    case missing
    /// The lookup could not decide (incomplete view, request failure,
    /// missing credentials) — absence is NOT proven.
    case notVerifiable
}

/// One record's lookup outcome.
struct PresenceResult: Equatable {
    let record: AdifRecord
    let presence: Presence
}

/// Result of one presence-check batch.
struct PresenceReport: Equatable {
    var results: [PresenceResult] = []
    /// Batch-level failure (e.g. the API key was rejected) — the results
    /// cover what could be checked; the rest is notVerifiable.
    var error: String?
}

/// Presence-check capability for cloud TX channels (File-In dry run):
/// looks records up in the target's logbook without uploading. qrz.com
/// implements it via FETCH; Club Log follows with its query endpoint
/// (backlog). The engine offers the dry run only to enabled targets
/// whose channel conforms.
@MainActor protocol PresenceCheckingTX: CloudTXChannel {
    /// Looks the records up in the logbook; read-only by contract — no
    /// upload, no store writes. `progress` reports (done, total) records.
    func checkPresence(_ records: [AdifRecord],
                       progress: @escaping (Int, Int) -> Void) async -> PresenceReport
}
