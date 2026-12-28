import Foundation

/// Parses N1MM-compatible contact UDP packets (N1MM Logger+, and N1MM-style
/// broadcasts from loggers such as RUMlogNG and MacLoggerDX):
/// - `<contactinfo>` → a QSO record (new contact).
/// - `<contactreplace>` → an edited contact. Two shapes exist:
///   N1MM Logger+ wraps a nested `<contactinfo>` plus `oldcall`/`oldtimestamp`
///   (replacement record + deletion of the previous version); RUMlogNG
///   broadcasts a flat replacement datagram (same element names as
///   contactinfo, no oldcall) preceded by a bare
///   `<contactreplace>YES</contactreplace>` announcement and a
///   `<contactdelete>` carrying the old contact — the deletion is debounced
///   and cancelled when the replacement arrives.
/// - `<contactdelete>` → a deletion broadcast (call + contact time, optional
///   GUID); RUMlogNG's edit variant carries a nested
///   `<contactreplace>YES</contactreplace>` hint, which is inert here.
///
/// Field facts from the N1MM documentation (appendices > External UDP
/// Messages), verified 13.12.2026:
/// - There is no QSO_DATE/TIME_ON; the contact time is the `<timestamp>`
///   element, "yyyy-MM-dd HH:mm:ss", broadcast in **UTC** (N1MM ≥ 1.0.5613).
/// - `<band>` is a shorthand in meters ("14" = 20 m) with localized decimal
///   delimiters ("3.5" vs "3,5" for 80 m). `<rxfreq>`/`<txfreq>` carry the
///   frequency in units of 10 Hz (352519 = 3.52519 MHz) and are the reliable
///   source for ADIF band derivation.
/// - `<mode>` uses logger-specific names ("CW", "PH"/"DI" in N1MM+); values
///   are passed through unchanged — refinement follows live-test evidence.
/// - Section/Zone are contest-dependent (NOT necessarily ARRL_SECT/CQZ), so
///   they are deliberately not mapped to those ADIF fields.
///
/// Datagrams with a foreign root element (RadioInfo, Spot, AppInfo …) are
/// ignored silently: senders may broadcast those to the same port every few
/// seconds and they are not errors.
struct N1MMContactInfoParser: QSOFormatParser {

    func parse(_ text: String) -> FormatParseResult {
        var records: [AdifRecord] = []
        var replacements: [AdifRecord] = []
        var deletions: [ContactDeletion] = []
        var malformedSkipped = 0

        // A <contactreplace> wraps a nested <contactinfo>; the nested block
        // matches the contactinfo regex too, so records inside replace blocks
        // are routed to `replacements`, not to the plain record list.
        let replaceRanges = Self.blockRanges(in: text, root: "contactreplace")
            .compactMap { Range($0, in: text) }
        for range in Self.blockRanges(in: text, root: "contactinfo") {
            guard let range = Range(range, in: text) else { continue }
            let block = String(text[range])
            guard let elements = Self.elements(of: block, root: "contactinfo") else {
                malformedSkipped += 1  // broken XML inside the block — was silent before
                continue
            }
            guard let record = Self.record(from: elements) else {
                malformedSkipped += 1  // record(from:) already logged the reason
                continue
            }
            if replaceRanges.contains(where: { $0.overlaps(range) }) {
                replacements.append(record)
            } else {
                records.append(record)
            }
        }
        for block in Self.blocks(in: text, root: "contactdelete") {
            guard let elements = Self.elements(of: block, root: "contactdelete") else { continue }
            if let deletion = Self.deletion(
                call: elements["call"],
                timestamp: elements["timestamp"],
                band: elements["band"],
                id: elements["id"] ?? elements["guid"]
            ) {
                deletions.append(deletion)
            } else {
                malformedSkipped += 1
                Self.logUnparsableDelete(block, root: "contactdelete")
            }
        }
        for block in Self.blocks(in: text, root: "contactreplace") {
            guard let elements = Self.elements(of: block, root: "contactreplace") else { continue }
            if let oldCall = elements["oldcall"], !oldCall.isEmpty {
                // N1MM standard: the old-contact half travels in oldcall/oldtimestamp.
                if let deletion = Self.deletion(
                    call: oldCall,
                    timestamp: elements["oldtimestamp"],
                    band: nil,
                    id: elements["id"] ?? elements["guid"]
                ) {
                    deletions.append(deletion)
                } else {
                    malformedSkipped += 1
                    Self.logUnparsableDelete(block, root: "contactreplace")
                }
                continue
            }
            // RUMlogNG sends the replacement as a flat contact block (same
            // element names as contactinfo); N1MM-style nested contactinfo is
            // already routed via the overlapping-range check above.
            if let call = elements["call"], !call.isEmpty,
               let timestamp = elements["timestamp"], !timestamp.isEmpty {
                if let record = Self.record(from: elements) {
                    replacements.append(record)
                } else {
                    malformedSkipped += 1  // record(from:) already logged the reason
                }
                continue
            }
            // Bare "<contactreplace>YES</contactreplace>" announcement that
            // precedes the replacement datagram — no data, nothing to do.
            BridgeLog.shared.info("N1MM replace announcement ignored (no contact data).")
        }
        // UDP datagrams are self-contained; there is no resumable fragment.
        return FormatParseResult(records: records, trailingFragment: "",
                                 replacements: replacements, deletions: deletions,
                                 malformedSkipped: malformedSkipped)
    }

    // MARK: - Block extraction

    /// Block-extraction regexes by root name, compiled once — this path is
    /// hit multiple times per UDP datagram (contactinfo, contactreplace,
    /// contactdelete) and recompiling the same literal patterns is pure
    /// overhead on the hot path.
    private static let blockRegexes: [String: NSRegularExpression] = {
        var regexes: [String: NSRegularExpression] = [:]
        for root in ["contactinfo", "contactreplace", "contactdelete"] {
            // Fixed literal pattern per root; if compilation ever failed,
            // blockRanges simply yields no blocks for that root.
            if let regex = try? NSRegularExpression(
                pattern: "<\(root)[\\s\\S]*?</\(root)>",
                options: [.caseInsensitive]) {
                regexes[root] = regex
            }
        }
        return regexes
    }()

    /// Ranges of every `<root>…</root>` block (case-insensitive). One datagram
    /// may carry a single XML document; be defensive and split out every block.
    private static func blockRanges(in text: String, root: String) -> [NSRange] {
        guard let regex = blockRegexes[root] else { return [] }
        let full = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: full).map(\.range)
    }

    private static func blocks(in text: String, root: String) -> [String] {
        blockRanges(in: text, root: root).compactMap {
            Range($0, in: text).map { String(text[$0]) }
        }
    }

    /// Parses one XML block; returns nil when parsing fails or the root
    /// element differs from the expected one.
    private static func elements(of block: String, root: String) -> [String: String]? {
        let delegate = N1MMElementCollector()
        let xmlParser = XMLParser(data: Data(block.utf8))
        xmlParser.delegate = delegate
        guard xmlParser.parse(), delegate.rootName == root else { return nil }
        return delegate.elements
    }

    // MARK: - Field mapping

    /// Timestamp variants seen in the wild, pre-compiled once (UTC, POSIX
    /// locale) — DateFormatter construction is expensive and this parse
    /// runs for every contact/delete datagram on the UDP hot path.
    private static let timestampFormatters: [DateFormatter] = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm",
    ].map { format in
        let formatter = DateFormatter()
        formatter.dateFormat = format
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }

    /// ADIF QSO_DATE (yyyyMMdd) + TIME_ON (HHmmss) stamp, rendered in UTC.
    private static let utcStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMddHHmmss"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static func record(from elements: [String: String]) -> AdifRecord? {
        guard let call = elements["call"], !call.isEmpty else {
            BridgeLog.shared.error("Skipped N1MM contact packet without callsign.")
            return nil
        }
        guard let timestamp = elements["timestamp"], !timestamp.isEmpty,
              let parsed = parseTimestamp(timestamp) else {
            BridgeLog.shared.error("Skipped N1MM contact packet for \(call): unparsable timestamp '\(elements["timestamp"] ?? "")'.")
            return nil
        }

        // Band: ADIF-style values ("20m") pass through; meter shorthands and
        // localized decimals ("3,5") are mapped via the frequency ladder. The
        // 10-Hz frequency fields win when present.
        var band = ""
        if let freq = Self.frequencyMHz(elements) {
            band = AdifFormatParser.band(forFrequencyMHz: freq)
        }
        if band.isEmpty, let shorthand = elements["band"], !shorthand.isEmpty {
            if let mhz = Double(shorthand.replacingOccurrences(of: ",", with: ".")) {
                band = AdifFormatParser.band(forFrequencyMHz: mhz)
            } else if AdifFormatParser.knownBandNames.contains(shorthand.lowercased()) {
                // Known ADIF-style band name ("20m", "2m"), normalized to
                // lowercase; unknown garbage stays empty and the no-band
                // guard below skips the packet.
                band = shorthand.lowercased()
            }
        }
        guard !band.isEmpty else {
            BridgeLog.shared.error("Skipped N1MM contact packet for \(call): no usable band/frequency.")
            return nil
        }

        guard let mode = elements["mode"], !mode.isEmpty else {
            BridgeLog.shared.error("Skipped N1MM contact packet for \(call): no mode.")
            return nil
        }

        // Normalisat: ADIF-named fields so `adifText` renders generically.
        var fields: [String: String] = [
            "CALL": call,
            "QSO_DATE": parsed.qsoDate,
            "TIME_ON": parsed.timeOn,
            "BAND": band,
            "MODE": mode,
        ]
        if let freq = Self.frequencyMHz(elements) {
            fields["FREQ"] = String(format: "%.5f", freq)
        }
        for (element, adifName) in [("snt", "RST_SENT"), ("rcv", "RST_RCVD"),
                                    ("gridsquare", "GRIDSQUARE"), ("name", "NAME"),
                                    ("qth", "QTH"), ("comment", "COMMENT"),
                                    ("operator", "OPERATOR"), ("mycall", "STATION_CALLSIGN"),
                                    ("contestname", "CONTEST")] {
            if let value = elements[element], !value.isEmpty { fields[adifName] = value }
        }
        if let id = elements["id"], !id.isEmpty {
            // GUID of the contact record; the key for ContactReplace/Delete
            // handling once the fan-out TX channels process edits.
            fields["APP_PT7MS_N1MMID"] = id
        }

        return AdifRecord(call: call, qsoDate: parsed.qsoDate, timeOn: parsed.timeOn,
                          band: band, mode: mode, rawFields: fields)
    }

    /// Builds a deletion from call + timestamp; band and GUID are best-effort
    /// (the engine matches by GUID first, then by call + exact contact time).
    private static func deletion(call: String?, timestamp: String?, band: String?,
                                 id: String?) -> ContactDeletion? {
        guard let call, !call.isEmpty else {
            BridgeLog.shared.error("Skipped N1MM delete packet without callsign.")
            return nil
        }
        guard let timestamp, !timestamp.isEmpty, let parsed = parseTimestamp(timestamp) else {
            BridgeLog.shared.error("Skipped N1MM delete packet for \(call): unparsable timestamp '\(timestamp ?? "")'.")
            return nil
        }
        var bandName: String?
        if let band, !band.isEmpty {
            if let mhz = Double(band.replacingOccurrences(of: ",", with: ".")) {
                bandName = AdifFormatParser.band(forFrequencyMHz: mhz)
            } else {
                bandName = band
            }
            if (bandName ?? "").isEmpty { bandName = nil }
        }
        return ContactDeletion(call: call, qsoDate: parsed.qsoDate, timeOn: parsed.timeOn,
                               band: bandName, n1mmID: (id?.isEmpty == false) ? id : nil)
    }

    /// Logs the raw content of a delete-shaped block that could not be turned
    /// into a deletion — packet-structure evidence for live debugging.
    private static func logUnparsableDelete(_ block: String, root: String) {
        let escaped = block.prefix(300).debugDescription
        BridgeLog.shared.error("Unparsable N1MM \(root) packet: \(escaped)")
    }

    /// `rxfreq`/`txfreq` are in units of 10 Hz → MHz = value / 100000.
    private static func frequencyMHz(_ elements: [String: String]) -> Double? {
        for key in ["txfreq", "rxfreq"] {
            if let raw = elements[key], let value = Double(raw), value > 0 {
                return value / 100_000
            }
        }
        return nil
    }

    private static func parseTimestamp(_ raw: String) -> (qsoDate: String, timeOn: String)? {
        for formatter in timestampFormatters {
            if let date = formatter.date(from: raw) {
                let utc = utcStampFormatter.string(from: date)
                return (String(utc.prefix(8)), String(utc.suffix(6)))
            }
        }
        return nil
    }
}

// MARK: - XML element collection

/// Collects all element → text pairs of one XML document; the first element
/// name is kept as the document root for packet-type filtering.
private final class N1MMElementCollector: NSObject, XMLParserDelegate {
    private(set) var rootName: String?
    private(set) var elements: [String: String] = [:]
    private var currentElement: String?
    private var currentText = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String] = [:]) {
        if rootName == nil { rootName = elementName.lowercased() }
        currentElement = elementName.lowercased()
        currentText = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName: String?) {
        let key = elementName.lowercased()
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { elements[key] = text }
        currentElement = nil
        currentText = ""
    }
}
