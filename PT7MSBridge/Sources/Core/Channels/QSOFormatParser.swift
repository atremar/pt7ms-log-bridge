import Foundation

/// A deletion broadcast (N1MM `<contactdelete>`, or the old-contact half of a
/// `<contactreplace>`): identifies the QSO by callsign + UTC contact time,
/// optionally by the sender's contact GUID.
struct ContactDeletion: Equatable {
    var call: String
    /// yyyyMMdd (UTC), same normalisat as `AdifRecord.qsoDate`.
    var qsoDate: String
    /// HHmmss (UTC), same normalisat as `AdifRecord.timeOn`.
    var timeOn: String
    /// Best-effort band from the broadcast; informational, not used for matching.
    var band: String?
    /// Sender's contact GUID, when the packet carries one.
    var n1mmID: String?
}

/// Result of one format parse pass.
struct FormatParseResult: Equatable {
    var records: [AdifRecord]
    /// Raw trailing text after the last complete record (may be an
    /// incomplete record); the source decides how to resume.
    var trailingFragment: String
    /// Records parsed from inside an edit (`<contactreplace>`): they update
    /// an already-known entry instead of adding a new one.
    var replacements: [AdifRecord] = []
    /// Deletion broadcasts seen in the same pass.
    var deletions: [ContactDeletion] = []
    /// Record-shaped blocks rejected by the minimum-field guards (or whose
    /// XML/element parsing failed). The parsers log each skip's raw content;
    /// this count lets the callers attribute the skips to their channel in
    /// the bridge log.
    var malformedSkipped: Int = 0
}

extension FormatParseResult {
    /// Log-line fragment for the skip count ("" when nothing was skipped).
    var skippedSuffix: String {
        malformedSkipped > 0 ? ", \(malformedSkipped) malformed record(s) skipped" : ""
    }
}

/// Parses one source format into the shared QSO normalisat.
///
/// Formats are transport-independent: the same parser serves a watched file,
/// a manually imported document or a reassembled UDP stream. Implementations
/// deliver only complete records and report unparsed tails via
/// `trailingFragment`. New formats (Cabrillo, N1MM XML, WSJT-X UDP) implement
/// this protocol and produce the same `AdifRecord` normalisat — everything
/// downstream (dedupe, ingest, fan-out) stays format-agnostic.
protocol QSOFormatParser {
    func parse(_ text: String) -> FormatParseResult
}
