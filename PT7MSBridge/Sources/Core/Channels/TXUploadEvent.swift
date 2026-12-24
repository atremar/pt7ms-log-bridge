import Foundation

/// Shared upload event model for every cloud TX channel (design doc
/// "Gemeinsame Cloud-TX-Bausteine"): one vocabulary across channels and
/// the fan-out engine's generic event dispatch. Channel specifics
/// surface in the message/detail texts, not in the event shape.
enum TXUploadEvent: Equatable {
    /// Upload confirmed by the target (created, duplicate, updated).
    /// `detail` carries channel-specific context for the log line
    /// (e.g. qrz.com "replaced an existing record"). `remoteID` is the
    /// target's server-side record ID (Club Log qsoid) — retained by the
    /// engine for delete mirroring; nil when the target sends none
    /// (QRZ by design, test-mode nulls).
    case uploaded(record: AdifRecord, detail: String?, remoteID: String?)
    /// Transient problem: the record stays pending, the engine retries
    /// with backoff (`retryAfter` honors the HTTP Retry-After header).
    case retryableFailure(record: AdifRecord, message: String, retryAfter: TimeInterval?)
    /// The record itself was rejected — marked failed in the store.
    case recordFailed(record: AdifRecord, message: String)
    /// Credential problem (invalid/expired key or token, or a record
    /// without a selectable log); the engine halts the target's queue
    /// until the next settings change.
    case authHalt(message: String)
    /// The target closed the connection for a massive limit violation
    /// (Club Log HTTP 444) — stop, no retry, no new connection.
    case banned(message: String)

    // MARK: - Delete mirroring (targets that support it)

    /// Delete confirmed (or idempotently nothing to delete).
    case deleted(record: AdifRecord)
    /// Transient delete problem — retried with backoff.
    case deleteRetryable(record: AdifRecord, message: String, retryAfter: TimeInterval?)
    /// Permanent delete failure — the record stays in the target.
    case deleteFailed(record: AdifRecord, message: String)
}
