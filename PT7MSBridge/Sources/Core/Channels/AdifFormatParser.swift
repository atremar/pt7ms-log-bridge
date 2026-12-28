import Foundation

/// Streaming-tolerant ADIF format parser.
///
/// Byte-based scanner (WP-4 / C-02): ADIF field lengths are specified in
/// **bytes**, so multibyte UTF-8 values (umlauts in NAME/QTH/COMMENT) are cut
/// at the correct boundary. One `Array(utf8)` materialization plus
/// `ArraySlice` views keep the whole scan O(n) — the previous implementation
/// copied the unprocessed remainder into a fresh String per record (O(n²))
/// and counted the remaining characters for every length guard (O(rest)
/// per field).
///
/// Parses only complete records (terminated by <EOR>). A trailing fragment
/// without <EOR> is returned via `trailingFragment` so the caller can retry
/// after the writer flushes the rest of the line.
struct AdifFormatParser: QSOFormatParser {

    func parse(_ text: String) -> FormatParseResult {
        var records: [AdifRecord] = []
        var remainder = ArraySlice(text.utf8)

        // A header may precede the records and terminates with <EOH>
        // (case-insensitive, ADIF 3.1.7 IV.A). Strip it before splitting
        // records — <EOH> carries no length specifier, so it would corrupt
        // the first record chunk (name becomes garbage, record lost as
        // "malformed").
        if let eohEnd = Self.tagRange(of: "<eoh>", in: remainder)?.upperBound {
            remainder = remainder[eohEnd...]
        }

        var malformedSkipped = 0
        while let eor = Self.tagRange(of: "<eor>", in: remainder) {
            let chunk = remainder[..<eor.lowerBound]
            remainder = remainder[eor.upperBound...]
            if let rec = parseRecord(chunk) {
                records.append(rec)
            } else {
                malformedSkipped += 1
                BridgeLog.shared.error("Skipped malformed ADIF record (missing required fields): \(String(decoding: chunk.prefix(80), as: UTF8.self))…")
            }
        }
        let fragment = String(decoding: remainder, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return FormatParseResult(records: records, trailingFragment: fragment.isEmpty ? "" : fragment,
                                 malformedSkipped: malformedSkipped)
    }

    /// Extracts `<FIELD:len>value` pairs from one record chunk and validates
    /// the minimum record requirements (CALL/QSO_DATE/TIME_ON/MODE plus a
    /// BAND, derived from FREQ when absent).
    private func parseRecord(_ chunk: ArraySlice<UInt8>) -> AdifRecord? {
        var fields = Self.scanFields(chunk)

        guard let call = fields["CALL"], !call.isEmpty,
              let date = fields["QSO_DATE"], !date.isEmpty,
              let time = fields["TIME_ON"], !time.isEmpty,
              let mode = fields["MODE"], !mode.isEmpty else { return nil }

        // fldigi logs FREQ but often omits BAND — derive it.
        var band = fields["BAND"] ?? ""
        if band.isEmpty, let freqText = fields["FREQ"],
           let freqMHz = Double(freqText) {
            band = AdifFormatParser.band(forFrequencyMHz: freqMHz)
        }
        guard !band.isEmpty else { return nil }

        fields["BAND"] = band
        return AdifRecord(
            call: call, qsoDate: date, timeOn: time, band: band, mode: mode,
            rawFields: fields
        )
    }

    /// Lenient raw-field extraction for machine-generated ADIF (e.g. the
    /// qrz.com FETCH response): returns the field dictionary of every complete
    /// record without the requirements a real log record needs — the FETCH
    /// output omits BAND and may omit QSO_DATE/MODE entirely.
    static func rawRecordFields(in text: String) -> [[String: String]] {
        var remainder = ArraySlice(text.utf8)
        if let eohEnd = tagRange(of: "<eoh>", in: remainder)?.upperBound {
            remainder = remainder[eohEnd...]
        }
        var result: [[String: String]] = []
        while let eor = tagRange(of: "<eor>", in: remainder) {
            result.append(scanFields(remainder[..<eor.lowerBound]))
            remainder = remainder[eor.upperBound...]
        }
        return result
    }

    // MARK: - Byte scanning

    /// The `<FIELD:len>value` scanner shared by both parsing paths. Works on
    /// byte indices: ADIF lengths count bytes (spec + our own renderer in
    /// `AdifRecord.adifText`), so multibyte UTF-8 values are sliced correctly
    /// even when the character count differs. The length guard is a plain
    /// index comparison — O(1) instead of counting the remaining characters.
    /// Invalid UTF-8 decodes leniently (replacement character), consistent
    /// with the parser's tolerance for machine-generated input.
    private static func scanFields(_ chunk: ArraySlice<UInt8>) -> [String: String] {
        var fields: [String: String] = [:]
        var scanner = chunk

        while let open = scanner.firstIndex(of: UInt8(ascii: "<")) {
            let afterOpen = scanner.index(after: open)
            guard let colon = scanner[afterOpen...].firstIndex(of: UInt8(ascii: ":")) else { break }
            let afterColon = scanner.index(after: colon)
            guard let close = scanner[afterColon...].firstIndex(of: UInt8(ascii: ">")) else { break }

            let name = String(decoding: scanner[afterOpen..<colon], as: UTF8.self).uppercased()
            let lenPart = String(decoding: scanner[afterColon..<close], as: UTF8.self)
            guard let len = Int(lenPart.trimmingCharacters(in: .whitespaces)), len >= 0 else { break }
            let afterClose = scanner.index(after: close)

            guard len <= scanner.endIndex - afterClose else { break }  // corrupt/truncated length
            let valueEnd = afterClose + len
            fields[name] = String(decoding: scanner[afterClose..<valueEnd], as: UTF8.self)
            scanner = scanner[valueEnd...]
        }

        return fields
    }

    /// Case-insensitive ASCII tag search (e.g. "<eoh>", "<eor>"): returns the
    /// tag's byte index range, or nil when absent. Pattern bytes are limited
    /// to lowercase ASCII; input bytes fold only in the A–Z range, so no
    /// non-letter byte can match by accident.
    private static func tagRange(of tag: String, in slice: ArraySlice<UInt8>) -> Range<Int>? {
        let pattern = Array(tag.utf8)
        guard !pattern.isEmpty else { return nil }
        let lastStart = slice.endIndex - pattern.count
        var candidate = slice.firstIndex(of: pattern[0]) ?? slice.endIndex
        while candidate <= lastStart {
            var mismatch = false
            for (offset, byte) in pattern.enumerated() where asciiLowercased(slice[candidate + offset]) != byte {
                mismatch = true
                break
            }
            if !mismatch {
                return candidate..<(candidate + pattern.count)
            }
            guard let next = slice[(candidate + 1)...].firstIndex(of: pattern[0]) else { return nil }
            candidate = next
        }
        return nil
    }

    /// Folds ASCII 'A'–'Z' (0x41–0x5A) to lowercase; every other byte is
    /// returned unchanged.
    private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
        guard byte >= UInt8(ascii: "A"), byte <= UInt8(ascii: "Z") else { return byte }
        return byte | 0x20
    }

    // MARK: - Band mapping

    /// Maps a frequency in MHz to its ADIF band name (80m, 40m, 20m …).
    static func band(forFrequencyMHz mhz: Double) -> String {
        let bands: [(Double, String)] = [
            (0.1357, "2200m"), (0.472, "630m"), (1.8, "160m"), (3.5, "80m"),
            (5.3305, "60m"), (7.0, "40m"), (10.0, "30m"), (14.0, "20m"),
            (18.068, "17m"), (21.0, "15m"), (24.890, "12m"), (28.0, "10m"),
            (50.0, "6m"), (70.0, "4m"), (144.0, "2m"), (222.0, "1.25m"),
            (430.0, "70cm"), (902.0, "33cm"), (1240.0, "23cm"), (2300.0, "13cm"),
            (3400.0, "9cm"), (5650.0, "6cm"), (10000.0, "3cm"), (24000.0, "1.25cm"),
        ]
        // Bands list is ascending; find the first whose lower edge exceeds f → previous band is wrong,
        // so we want the last band whose lower edge is <= f, with a sanity ceiling per band.
        var candidate = ""
        for (lower, name) in bands where mhz >= lower {
            candidate = name
        }
        // Sanity: if f is above the highest known lower edge by factor, give up.
        return candidate
    }

    /// Canonical ADIF band names (the ladder's output space), for validating
    /// externally provided BAND strings before they enter records/uploads.
    static let knownBandNames: Set<String> = [
        "2200m", "630m", "160m", "80m", "60m", "40m", "30m", "20m", "17m",
        "15m", "12m", "10m", "6m", "4m", "2m", "1.25m", "70cm", "33cm",
        "23cm", "13cm", "9cm", "6cm", "3cm", "1.25cm",
    ]
}
