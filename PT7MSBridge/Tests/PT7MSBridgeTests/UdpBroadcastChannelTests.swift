import XCTest
@testable import PT7MSBridge

/// Tests for the universal UDP broadcast channel (design doc "UDP ADIF"):
/// settings defaults, the per-record observation summary, log truncation,
/// the QsoLoggedInfoAdif envelope and the cross-format dedupe equivalence.
/// The UDP transport itself is not tested here (no network in unit tests) —
/// it mirrors the proven N1MM channel.
final class UdpBroadcastChannelTests: XCTestCase {

    // MARK: - Settings defaults

    func testSettingsDefaultsDecode() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(settings.adifUdpEnabled)
        XCTAssertEqual(settings.adifUdpPort, 2333)
        XCTAssertFalse(settings.adifUdpArchiveEnabled)
        XCTAssertEqual(settings.adifUdpArchivePath, "~/Documents/PT7MSbridge/archive/udp-in")
    }

    func testLegacyArchivePathDefaultsMigrate() throws {
        // Settings written before the 24.12.2026 rename carry the old defaults.
        let json = """
            {"udpArchivePath": "~/Documents/PT7MSbridge/archive/udp",
             "adifUdpArchivePath": "~/Documents/PT7MSbridge/archive/adif"}
            """
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.udpArchivePath, "~/Documents/PT7MSbridge/archive/udp-n1mm")
        XCTAssertEqual(settings.adifUdpArchivePath, "~/Documents/PT7MSbridge/archive/udp-in")
    }

    func testCustomizedArchivePathsSurviveMigration() throws {
        let json = """
            {"udpArchivePath": "~/Logs/mine", "adifUdpArchivePath": "~/Logs/adif"}
            """
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.udpArchivePath, "~/Logs/mine")
        XCTAssertEqual(settings.adifUdpArchivePath, "~/Logs/adif")
    }

    func testSettingsRoundTripKeepsAdifUdpFields() throws {
        let settings = AppSettings.default
            .with(adifUdpEnabled: true, adifUdpPort: 2222, adifUdpArchiveEnabled: true)
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertTrue(decoded.adifUdpEnabled)
        XCTAssertEqual(decoded.adifUdpPort, 2222)
        XCTAssertTrue(decoded.adifUdpArchiveEnabled)
    }

    // MARK: - Observation summary

    private func parseRecord(_ adif: String) -> AdifRecord {
        let result = AdifFormatParser().parse(adif)
        XCTAssertEqual(result.records.count, 1, "test setup: sample must parse to one record")
        return result.records[0]
    }

    @MainActor
    func testSummaryShowsFrequencyExactlyAsReceived() {
        let record = parseRecord("<CALL:6>DL1XYZ<QSO_DATE:8>20261224<TIME_ON:6>120000"
                                 + "<MODE:3>SSB<FREQ:9>14.025000<EOR>")
        let summary = UdpBroadcastChannel.summary(for: record)
        XCTAssertTrue(summary.contains("call=DL1XYZ"), summary)
        // The raw value, not a normalized one — the 10-Hz-vs-MHz question is
        // what the observation exists to answer.
        XCTAssertTrue(summary.contains("freq=14.025000"), summary)
        XCTAssertTrue(summary.contains("mode=SSB"), summary)
        XCTAssertTrue(summary.contains("qso=20261224 120000"), summary)
    }

    @MainActor
    func testSummaryFallsBackToBandWhenFreqAbsent() {
        let record = parseRecord("<CALL:6>DL1XYZ<QSO_DATE:8>20261224<TIME_ON:6>120000"
                                 + "<MODE:2>CW<BAND:3>20m<EOR>")
        let summary = UdpBroadcastChannel.summary(for: record)
        XCTAssertTrue(summary.contains("band=20m"), summary)
        XCTAssertFalse(summary.contains("freq="), summary)
    }

    // MARK: - Log truncation

    @MainActor
    func testTruncatedCapsLongText() {
        let long = String(repeating: "x", count: 400)
        let cut = UdpBroadcastChannel.truncated(long)
        XCTAssertEqual(cut.count, 301) // 300 chars + ellipsis
        XCTAssertTrue(cut.hasSuffix("…"))
    }

    @MainActor
    func testTruncatedKeepsShortText() {
        XCTAssertEqual(UdpBroadcastChannel.truncated("short"), "short")
    }

    // MARK: - Observe detail (26.12.2026)

    @MainActor
    func testContactObserveDetailSingleQSOShowsCallBandMode() {
        let record = parseRecord("<CALL:8>HB9HID/M<QSO_DATE:8>20261226<TIME_ON:6>231410 <BAND:3>40m<MODE:3>SSB<EOR>")
        XCTAssertEqual(
            UdpBroadcastChannel.contactObserveDetail(records: [record],
                                                     deletionCount: 0, replacementCount: 0),
            "HB9HID/M 40m SSB")
    }

    @MainActor
    func testContactObserveDetailCountsOmitZeroParts() {
        XCTAssertEqual(
            UdpBroadcastChannel.contactObserveDetail(records: [],
                                                     deletionCount: 1, replacementCount: 0),
            "1 deletion(s)")
        let a = parseRecord("<CALL:5>HB9AB<QSO_DATE:8>20261226<TIME_ON:6>120000 <BAND:3>20m<MODE:3>SSB<EOR>")
        let b = parseRecord("<CALL:5>HB9CD<QSO_DATE:8>20261226<TIME_ON:6>120100 <BAND:3>20m<MODE:3>SSB<EOR>")
        XCTAssertEqual(
            UdpBroadcastChannel.contactObserveDetail(records: [a, b],
                                                     deletionCount: 1, replacementCount: 1),
            "2 QSO · 1 deletion(s) · 1 replacement(s)")
        XCTAssertNil(UdpBroadcastChannel.contactObserveDetail(records: [],
                                                              deletionCount: 0, replacementCount: 0))
    }

    @MainActor
    func testAdifObserveDetailShowsCallBandMode() {
        let record = parseRecord("<CALL:6>DL1XYZ<QSO_DATE:8>20261224<TIME_ON:6>120000<MODE:2>CW<BAND:3>20m<EOR>")
        XCTAssertEqual(UdpBroadcastChannel.adifObserveDetail(for: [record]), "DL1XYZ 20m CW")
        XCTAssertNil(UdpBroadcastChannel.adifObserveDetail(for: []))
    }

    @MainActor
    func testObserveHistoryTailCapsAtFifty() {
        let model = FanoutStatusModel()
        for i in 0..<55 {
            model.applyAdifUdpDatagram(UdpDatagramInfo(receivedAt: Date(), byteCount: i,
                                                       kindLabel: "ADIF", detail: nil))
        }
        XCTAssertEqual(model.adifUdpObserveEntries.count, 50)
        XCTAssertEqual(model.adifUdpObserveEntries.first?.byteCount, 54) // newest first
        XCTAssertEqual(model.adifUdpObserveEntries.last?.byteCount, 5)
    }

    // MARK: - QsoLoggedInfoAdif envelope (RUMlogNG ADIF broadcast)

    /// Live sample: RUMlogNG 6.6.2 datagram captured 24.12.2026 (raw
    /// archive), trimmed to the essential fields. This is the envelope half
    /// of the captured BEIDES pair — the contactinfo half is
    /// `contactinfoSample` below.
    static let envelopeSample = """
        <?xml version="1.0" encoding="UTF-8"?>
        <QsoLoggedInfoAdif>
            <AppVersion>RUMlogNG 6.6.2</AppVersion>
            <ADIF>&lt;call:8&gt;HB9HID/M &lt;qso_date:8&gt;20261224 &lt;time_on:6&gt;230811 &lt;band:3&gt;40m &lt;freq:8&gt;7.133000 &lt;mode:3&gt;SSB &lt;station_callsign:7&gt;PT7MS/M &lt;eor&gt;</ADIF>
        </QsoLoggedInfoAdif>
        """

    /// Live sample: the contactinfo half of the same BEIDES pair — RUMlogNG
    /// sends BOTH formats to every configured target, so both listeners see
    /// the same QSO (observed 24.12.2026).
    static let contactinfoSample = """
        <?xml version="1.0" encoding="UTF-8"?>
        <contactinfo>
            <contestname>Rag Chewing</contestname>
            <timestamp>2026-12-24 23:08:11</timestamp>
            <mycall>PT7MS/M</mycall>
            <band>7</band>
            <txfreq>713300</txfreq>
            <mode>SSB</mode>
            <call>HB9HID/M</call>
        </contactinfo>
        """

    @MainActor
    func testEnvelopePayloadExtraction() {
        let payload = UdpBroadcastChannel.envelopePayload(in: Self.envelopeSample)
        XCTAssertNotNil(payload)
        XCTAssertEqual(payload?.appVersion, "RUMlogNG 6.6.2")
        XCTAssertTrue(payload?.adif.hasPrefix("<call:8>HB9HID/M") == true)
        XCTAssertTrue(payload?.adif.contains("<freq:8>7.133000") == true)
        XCTAssertTrue(payload?.adif.hasSuffix("<eor>") == true)
    }

    @MainActor
    func testEnvelopePayloadParsesToRecord() {
        guard let payload = UdpBroadcastChannel.envelopePayload(in: Self.envelopeSample) else {
            return XCTFail("envelope not detected")
        }
        let result = AdifFormatParser().parse(payload.adif)
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records.first?.call, "HB9HID/M")
        XCTAssertEqual(result.records.first?.rawFields["FREQ"], "7.133000")
        XCTAssertEqual(result.records.first?.band, "40m")
    }

    @MainActor
    func testRawAdifIsNotDetectedAsEnvelope() {
        let raw = "<CALL:6>DL1XYZ<QSO_DATE:8>20261224<TIME_ON:6>120000<MODE:2>CW<BAND:3>20m<EOR>"
        XCTAssertNil(UdpBroadcastChannel.envelopePayload(in: raw))
    }

    @MainActor
    func testUnescapeKeepsEscapedEntityText() {
        // &amp; last: "&amp;lt;" must survive as "&lt;", not become "<".
        XCTAssertEqual(UdpBroadcastChannel.unescapeEntities("&amp;lt;&lt;"), "&lt;<")
    }

    // MARK: - Cross-format dedupe equivalence (captured BEIDES pair)

    /// The gate for the later routing decision: the same QSO arriving as
    /// N1MM contactinfo (10-Hz txfreq, meter-shorthand band, timestamp
    /// element) and as escaped-ADIF envelope (MHz FREQ, ADIF band name) must
    /// normalize to the SAME dedupeKey — otherwise BEIDES would double-upload.
    /// FREQ precision differs ("7.13300" vs "7.133000") but FREQ is not part
    /// of the key.
    @MainActor
    func testDedupeKeyEquivalentAcrossFormats() {
        let n1mm = N1MMContactInfoParser().parse(Self.contactinfoSample)
        XCTAssertEqual(n1mm.records.count, 1)
        guard let payload = UdpBroadcastChannel.envelopePayload(in: Self.envelopeSample) else {
            return XCTFail("envelope not detected")
        }
        let adif = AdifFormatParser().parse(payload.adif)
        XCTAssertEqual(adif.records.count, 1)
        XCTAssertEqual(n1mm.records[0].dedupeKey, adif.records[0].dedupeKey,
                       "BEIDES double arrival must collapse in the hub dedupe")
    }

    // MARK: - N1MM sniffing on the universal listener

    @MainActor
    func testUniversalListenerParsesContactinfo() {
        let result = N1MMContactInfoParser().parse(Self.contactinfoSample)
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records.first?.call, "HB9HID/M")
        XCTAssertEqual(result.records.first?.band, "40m")
        XCTAssertEqual(result.records.first?.rawFields["FREQ"], "7.13300")
    }

    // MARK: - Format sniffing + archive extension

    @MainActor
    func testClassifyDetectsAllThreeFormats() {
        XCTAssertEqual(UdpBroadcastChannel.classify(Self.contactinfoSample), .n1mmContact)
        XCTAssertEqual(UdpBroadcastChannel.classify(Self.envelopeSample), .envelope)
        XCTAssertEqual(UdpBroadcastChannel.classify("<CALL:6>DL1XYZ<QSO_DATE:8>20261224<TIME_ON:6>120000<MODE:2>CW<BAND:3>20m<EOR>"), .rawAdif)
        // Foreign N1MM-family XML (RadioInfo/Spot/AppInfo spam) — silently
        // skipped by the ingest, never archived.
        XCTAssertEqual(UdpBroadcastChannel.classify("<?xml version=\"1.0\"?><RadioInfo><freq>14025000</freq></RadioInfo>"), .foreignXML)
    }

    @MainActor
    func testArchiveExtensionFollowsKind() {
        XCTAssertEqual(UdpBroadcastChannel.archiveExtension(for: .n1mmContact), ".xml")
        XCTAssertEqual(UdpBroadcastChannel.archiveExtension(for: .envelope), ".xml")
        XCTAssertEqual(UdpBroadcastChannel.archiveExtension(for: .rawAdif), ".adif")
        XCTAssertEqual(UdpBroadcastChannel.archiveExtension(for: .foreignXML), ".dat")
    }

    // MARK: - Health provider

    @MainActor
    func testAdifUdpDisabledIsOffWithoutStats() {
        let model = FanoutStatusModel()
        model.applyAdifUdp(.disabled)
        let health = model.adifUdpHealth()
        XCTAssertEqual(health.id, .adifUdpRX)
        XCTAssertEqual(health.severity, .off)
        XCTAssertEqual(health.stateText, "off")
        XCTAssertNil(health.statsText)
    }

    @MainActor
    func testAdifUdpListeningShowsReceiving() {
        // 29.12.2026: listening is "receiving" — the waiting/receiving
        // nuance is retired (the status pages already used the word).
        let model = FanoutStatusModel()
        model.applyAdifUdp(.listening)
        XCTAssertEqual(model.adifUdpHealth().stateText, "receiving")
        XCTAssertEqual(model.adifUdpHealth().severity, .healthy)
    }

    @MainActor
    func testAdifUdpFailedCarriesDetailText() {
        let model = FanoutStatusModel()
        model.applyAdifUdp(.failed("port busy"))
        let health = model.adifUdpHealth()
        XCTAssertEqual(health.severity, .attention)
        XCTAssertEqual(health.detailText, "port busy")
    }

    // MARK: - Display name

    func testAdifUdpDisplayName() {
        XCTAssertEqual(ChannelID.adifUdpRX.displayName, "UDP In")
    }
}
