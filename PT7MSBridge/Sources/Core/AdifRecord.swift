import Foundation

/// One parsed ADIF record.
struct AdifRecord: Codable, Equatable {
    var call: String
    var qsoDate: String   // yyyyMMdd
    var timeOn: String    // HHmmss
    var band: String
    var mode: String
    var rawFields: [String: String]

    /// Stable hash key: call + date/time + band + mode (mirrors RUMlog "No Dupes").
    var dedupeKey: String {
        "\(call.uppercased())|\(qsoDate)|\(timeOn)|\(band.uppercased())|\(mode.uppercased())"
    }

    /// QSO start as a Date (UTC), derived from QSO_DATE + TIME_ON; nil if unparsable.
    var qsoDateTime: Date? {
        DateFormatter.utcStamp.date(from: qsoDate + timeOn)
    }

    /// TIME_ON ("HHmm" or "HHmmss") as seconds since midnight; nil if malformed.
    var timeOnSeconds: Int? { AdifRecord.timeSeconds(timeOn) }

    /// TIME_OFF from rawFields as seconds since midnight; nil if absent/malformed.
    var timeOffSeconds: Int? { rawFields["TIME_OFF"].flatMap(AdifRecord.timeSeconds) }

    /// Parses "HHmm" or "HHmmss" to seconds since midnight.
    static func timeSeconds(_ stamp: String) -> Int? {
        let digits = stamp.filter(\.isNumber)
        guard digits.count == 4 || digits.count == 6 else { return nil }
        guard let h = Int(digits.prefix(2)),
              let m = Int(digits.dropFirst(2).prefix(2)) else { return nil }
        let s = digits.count == 6 ? Int(digits.suffix(2)) ?? 0 : 0
        guard h < 24, m < 60, s < 60 else { return nil }
        return h * 3600 + m * 60 + s
    }

    /// Match helper for verifying imports against RUMlogNG's ADIF export.
    ///
    /// RUMlogNG maps the QSO *end* time into its exported `time_on` (observed
    /// for every import: exported time_on == sent TIME_OFF), so an exact
    /// `dedupeKey` comparison against its export always fails for QSOs longer
    /// than a minute. Instead: match call/date/band/mode and require the
    /// remote start time to fall inside our [TIME_ON, TIME_OFF] window.
    func isSameQso(as remote: AdifRecord) -> Bool {
        guard call.uppercased() == remote.call.uppercased(),
              qsoDate == remote.qsoDate,
              band.uppercased() == remote.band.uppercased(),
              mode.uppercased() == remote.mode.uppercased(),
              let start = timeOnSeconds,
              let remoteStart = remote.timeOnSeconds else { return false }
        let end = timeOffSeconds ?? start
        return (start...max(start, end) + 1).contains(remoteStart)
    }

    /// Minimal valid ADIF rendering for forwarding.
    var adifText: String {
        rawFields
            .map { "<\($0.key.uppercased()):\($0.value.utf8.count)>\($0.value)" }
            .joined() + "<EOR>\n"
    }
}

private extension DateFormatter {
    /// ADIF QSO_DATE (yyyyMMdd) + TIME_ON (HHmmss) in UTC.
    static let utcStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
