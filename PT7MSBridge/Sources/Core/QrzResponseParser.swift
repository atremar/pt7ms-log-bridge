import Foundation

/// Parsed response of the QRZ Logbook API (name=value pairs, urlencoded).
/// Documented results: RESULT=OK | REPLACE | FAIL | AUTH | PARTIAL, plus
/// REASON, LOGID/LOGIDS, COUNT and (FETCH) ADIF.
struct QrzResponse: Equatable {
    enum Result: Equatable {
        case ok, replace, fail, auth, partial, unknown(String)
    }

    var result: Result
    var reason: String?
    var logids: [String]
    var count: Int?
    /// FETCH with TYPE:ADIF returns the matched QSOs as ADIF data
    /// (percent-encoded inside the response body).
    var adif: String?
}

/// Parser for QRZ Logbook API responses plus builders for its POST bodies.
/// Kept side-effect free so the fragile protocol details are unit-testable.
enum QrzResponseParser {

    /// Parses `RESULT=OK&LOGID=123&COUNT=1`-style bodies. Unknown keys are
    /// ignored so future API additions do not break parsing. The FETCH ADIF
    /// value swallows the rest of the body: qrz.com HTML-escapes the ADIF
    /// ("&lt;call:6&gt;…"), so it contains no raw "&" pair separator and is
    /// always the last parameter.
    static func parse(_ body: String) -> QrzResponse {
        var result = QrzResponse.Result.unknown("")
        var reason: String?
        var logids: [String] = []
        var count: Int?
        var adif: String?

        var remainder = Substring(body)
        while !remainder.isEmpty {
            guard let eq = remainder.firstIndex(of: "=") else { break }
            let key = String(remainder[remainder.startIndex..<eq])
            let valueStart = remainder.index(after: eq)
            var value: Substring
            if key == "ADIF" {
                value = remainder[valueStart...]
                remainder = Substring("")
            } else if let nextAmp = remainder[valueStart...].firstIndex(of: "&") {
                value = remainder[valueStart..<nextAmp]
                remainder = remainder[remainder.index(after: nextAmp)...]
            } else {
                value = remainder[valueStart...]
                remainder = Substring("")
            }
            let decoded = decode(String(value))
            switch key {
            case "RESULT":
                switch decoded.uppercased() {
                case "OK": result = .ok
                case "REPLACE": result = .replace
                case "FAIL": result = .fail
                case "AUTH": result = .auth
                case "PARTIAL": result = .partial
                default: result = .unknown(decoded)
                }
            case "REASON":
                reason = decoded
            case "LOGID", "LOGIDS":
                logids.append(contentsOf: decoded.split(separator: ",").map(String.init))
            case "COUNT":
                count = Int(decoded)
            case "ADIF":
                adif = decoded
            default:
                break
            }
        }
        return QrzResponse(result: result, reason: reason, logids: logids,
                           count: count, adif: adif)
    }

    /// Builds the urlencoded POST body for an INSERT action.
    static func insertRequestBody(apiKey: String, adif: String) -> String {
        "KEY=\(encode(apiKey))&ACTION=INSERT&ADIF=\(encode(adif))"
    }

    /// Result-page limit for FETCH actions. The delete path checks received
    /// record counts against this bound to detect truncated views (C-06);
    /// changing it changes both the request and the truncation check.
    static let fetchMaxResults = 250

    /// Builds the urlencoded POST body for a FETCH action: the QSO's callsign
    /// restricted to its exact UTC day. TYPE:ADIF (the default) makes the
    /// response carry `APP_QRZLOG_LOGID` per record for the client-side exact
    /// match — LOGIDs are used transiently and never persisted. `afterLogID`
    /// pages through results (QRZ-documented: MAX 250 per page, cursor =
    /// highest logid + 1, until a short page) so the delete path sees a
    /// provably complete view (C-06).
    static func fetchRequestBody(apiKey: String, call: String, qsoDate: String,
                                 afterLogID: Int = 0) -> String {
        let day = isoDay(qsoDate)
        let option = "CALL:\(call),BETWEEN:\(day)+\(day),TYPE:ADIF,MAX:\(fetchMaxResults),AFTERLOGID:\(afterLogID)"
        return "KEY=\(encode(apiKey))&ACTION=FETCH&OPTION=\(encode(option))"
    }

    /// Builds the urlencoded POST body for a day-wide FETCH (the File-In
    /// dry run): no callsign filter — BETWEEN pins the UTC day, so one
    /// request serves every QSO of that day. Same paging contract as the
    /// per-record FETCH (MAX 250, AFTERLOGID cursor).
    static func fetchDayRequestBody(apiKey: String, day: String,
                                    afterLogID: Int = 0) -> String {
        let iso = isoDay(day)
        let option = "BETWEEN:\(iso)+\(iso),TYPE:ADIF,MAX:\(fetchMaxResults),AFTERLOGID:\(afterLogID)"
        return "KEY=\(encode(apiKey))&ACTION=FETCH&OPTION=\(encode(option))"
    }

    /// Builds the urlencoded POST body for a DELETE action.
    /// Note: there is no undo — deleted records cannot be recovered.
    static func deleteRequestBody(apiKey: String, logids: [String]) -> String {
        "KEY=\(encode(apiKey))&ACTION=DELETE&LOGIDS=\(encode(logids.joined(separator: ",")))"
    }

    /// ADIF QSO_DATE (yyyyMMdd) → the YYYY-MM-DD format the FETCH BETWEEN
    /// option expects. Malformed input passes through (the server rejects it).
    static func isoDay(_ adifDate: String) -> String {
        guard adifDate.count == 8, adifDate.allSatisfy(\.isNumber) else { return adifDate }
        return "\(adifDate.prefix(4))-\(adifDate.dropFirst(4).prefix(2))-\(adifDate.suffix(2))"
    }

    /// True when a FAIL reason looks like a duplicate report (an idempotent
    /// re-upload of a record QRZ already has). The exact wording is unverified
    /// — confirmed in the live test, then tightened.
    static func isDuplicateReason(_ reason: String?) -> Bool {
        guard let reason else { return false }
        let lowered = reason.lowercased()
        return lowered.contains("duplicate") || lowered.contains("already")
    }

    /// True when a FAIL reason reads like a server-side internal error (the
    /// live repro: "QRZ Internal Error: Unable to add QSO to database") —
    /// QRZ's own trouble, not a verdict on the record's data. Such records
    /// stay pending and retry with backoff instead of failing terminally
    /// (the Clublog 500-after-write stance). The exact wording is unverified
    /// — confirmed in the live repro, then tightened.
    static func isInternalErrorReason(_ reason: String?) -> Bool {
        guard let reason else { return false }
        return reason.lowercased().contains("internal error")
    }

    private static func decode(_ value: some StringProtocol) -> String {
        let percentDecoded = value.removingPercentEncoding ?? String(value)
        return decodeHtmlEntities(in: percentDecoded)
    }

    /// HTML entities qrz.com escapes into response values (the FETCH ADIF
    /// arrives as "&lt;call:6&gt;…"). No pattern is a prefix of another, so the
    /// longest match at each "&" is unambiguous; emitted replacements are
    /// never rescanned ("&amp;lt;" decodes to "&lt;", not "<"). "&amp;" stays
    /// last to document the chain semantics it replaces.
    private static let htmlEntities: [(pattern: String, replacement: String)] = [
        ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
        ("&apos;", "'"), ("&#39;", "'"), ("&amp;", "&"),
    ]

    /// Single-pass entity decoder (C-29): one scan per value resolves every
    /// entity — the previous `replacingOccurrences` chain re-scanned and
    /// re-allocated the whole string five times per `&`-bearing value, which
    /// the FETCH ADIF blob always is.
    private static func decodeHtmlEntities(in value: String) -> String {
        guard value.contains("&") else { return value }
        var decoded = String()
        decoded.reserveCapacity(value.count)
        var index = value.startIndex
        while index < value.endIndex {
            guard value[index] == "&" else {
                decoded.append(value[index])
                index = value.index(after: index)
                continue
            }
            let remainder = value[index...]
            var matched = false
            for (pattern, replacement) in QrzResponseParser.htmlEntities
            where remainder.hasPrefix(pattern) {
                decoded += replacement
                index = value.index(index, offsetBy: pattern.count)
                matched = true
                break
            }
            if !matched {
                decoded.append(value[index])
                index = value.index(after: index)
            }
        }
        return decoded
    }

    /// Percent-encoding for POST form values. Over-encoding is always safe, so
    /// only unreserved characters stay raw — this covers `&`, `+` and `<` inside
    /// ADIF data, which plain `.urlQueryAllowed` would leave unencoded.
    private static func encode(_ value: String) -> String {
        let unreserved = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }
}
