import XCTest
@testable import PT7MSBridge

final class N1MMContactInfoParserTests: XCTestCase {

    /// Contact packet from the N1MM documentation (appendices > External UDP
    /// Messages), closing tags restored.
    private let docsPacket = """
    <?xml version="1.0" encoding="utf-8"?>
    <contactinfo>
    <app>N1MM</app>
    <contestname>CWOPS</contestname>
    <contestnr>73</contestnr>
    <timestamp>2020-01-17 16:43:38</timestamp>
    <mycall>W2XYZ</mycall>
    <band>3.5</band>
    <rxfreq>352519</rxfreq>
    <txfreq>352519</txfreq>
    <mode>CW</mode>
    <call>W1AW</call>
    <snt>599</snt>
    <sntnr>5</sntnr>
    <rcv>599</rcv>
    <zone>0</zone>
    <IsOriginal>False</IsOriginal>
    <StationName>CONTEST-PC</StationName>
    <ID>f9ffac4fcd3e479ca86e137df1338531</ID>
    <SentExchange>XYZ NY</SentExchange>
    </contactinfo>
    """

    private func packet(timestamp: String, call: String = "W1AW", band: String? = "20m") -> String {
        var xml = "<contactinfo><timestamp>\(timestamp)</timestamp><mode>CW</mode><call>\(call)</call>"
        if let band { xml += "<band>\(band)</band>" }
        xml += "</contactinfo>"
        return xml
    }

    func testDocsPacketParses() {
        let result = N1MMContactInfoParser().parse(docsPacket)
        XCTAssertEqual(result.records.count, 1)
        let rec = result.records[0]
        XCTAssertEqual(rec.call, "W1AW")
        XCTAssertEqual(rec.qsoDate, "20200117")   // timestamp is UTC
        XCTAssertEqual(rec.timeOn, "164338")
        XCTAssertEqual(rec.band, "80m")           // txfreq 352519 = 3.52519 MHz
        XCTAssertEqual(rec.mode, "CW")
        XCTAssertEqual(rec.rawFields["RST_SENT"], "599")
        XCTAssertEqual(rec.rawFields["RST_RCVD"], "599")
        XCTAssertEqual(rec.rawFields["FREQ"], "3.52519")
        XCTAssertEqual(rec.rawFields["STATION_CALLSIGN"], "W2XYZ")
        XCTAssertEqual(rec.rawFields["CONTEST"], "CWOPS")
        XCTAssertEqual(rec.rawFields["APP_PT7MS_N1MMID"], "f9ffac4fcd3e479ca86e137df1338531")
        // Dedupe key is stable and complete.
        XCTAssertEqual(rec.dedupeKey, "W1AW|20200117|164338|80M|CW")
    }

    func testBandShorthandWithLocalizedDelimiter() {
        // 80 m expressed as "3,5" without any frequency element.
        let result = N1MMContactInfoParser().parse(packet(timestamp: "2026-12-13 18:24:33", band: "3,5"))
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].band, "80m")
    }

    func testAdifStyleBandPassesThrough() {
        let result = N1MMContactInfoParser().parse(packet(timestamp: "2026-12-13 18:24:33", band: "20m"))
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].band, "20m")
    }

    func testMinuteResolutionTimestamp() {
        let result = N1MMContactInfoParser().parse(packet(timestamp: "2026-12-13 18:24"))
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].qsoDate, "20261213")
        XCTAssertEqual(result.records[0].timeOn, "182400")
    }

    func testForeignPacketsIgnored() {
        // RadioInfo is broadcast to the same port every ~10 s; it must never
        // surface as a record or as an error.
        let radio = "<RadioInfo><app>N1MM</app><Freq>352211</Freq><Mode>CW</Mode></RadioInfo>"
        XCTAssertEqual(N1MMContactInfoParser().parse(radio).records.count, 0)
    }

    func testMalformedPacketsSkipped() {
        // No timestamp.
        XCTAssertEqual(N1MMContactInfoParser().parse("<contactinfo><call>W1AW</call><mode>CW</mode></contactinfo>").records.count, 0)
        // No call.
        XCTAssertEqual(N1MMContactInfoParser().parse("<contactinfo><timestamp>2026-12-13 18:24:33</timestamp><mode>CW</mode></contactinfo>").records.count, 0)
        // No mode.
        XCTAssertEqual(N1MMContactInfoParser().parse("<contactinfo><timestamp>2026-12-13 18:24:33</timestamp><call>W1AW</call></contactinfo>").records.count, 0)
        // No band/frequency at all.
        XCTAssertEqual(N1MMContactInfoParser().parse(packet(timestamp: "2026-12-13 18:24:33", band: nil)).records.count, 0)
    }

    func testMultipleBlocksInOneDatagram() {
        let text = packet(timestamp: "2026-12-13 18:24:33", call: "W1AW")
            + packet(timestamp: "2026-12-13 18:25:10", call: "DL1ABC")
        let result = N1MMContactInfoParser().parse(text)
        XCTAssertEqual(result.records.count, 2)
        XCTAssertEqual(result.records.map(\.call), ["W1AW", "DL1ABC"])
    }

    // MARK: - Edits and deletes

    func testContactDeleteParsesToDeletion() {
        let xml = """
        <contactdelete>
        <StationName>CONTEST-PC</StationName>
        <call>W1AW</call>
        <timestamp>2026-12-13 18:24:33</timestamp>
        <band>20m</band>
        <ID>f9ffac4fcd3e479ca86e137df1338531</ID>
        </contactdelete>
        """
        let result = N1MMContactInfoParser().parse(xml)
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.deletions.count, 1)
        let deletion = result.deletions[0]
        XCTAssertEqual(deletion.call, "W1AW")
        XCTAssertEqual(deletion.qsoDate, "20261213")
        XCTAssertEqual(deletion.timeOn, "182433")
        XCTAssertEqual(deletion.band, "20m")
        XCTAssertEqual(deletion.n1mmID, "f9ffac4fcd3e479ca86e137df1338531")
    }

    func testContactReplaceYieldsReplacementAndDeletion() {
        let xml = """
        <contactreplace>
        <oldcall>W1AW</oldcall>
        <oldtimestamp>2026-12-13 18:24:33</oldtimestamp>
        <StationName>CONTEST-PC</StationName>
        <contactinfo>
        <timestamp>2026-12-13 18:24:33</timestamp>
        <band>20m</band>
        <mode>CW</mode>
        <call>K1TTT</call>
        <name>Edited Name</name>
        </contactinfo>
        </contactreplace>
        """
        let result = N1MMContactInfoParser().parse(xml)
        // The nested contact is an edit, not a fresh contact.
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.replacements.count, 1)
        XCTAssertEqual(result.replacements[0].call, "K1TTT")
        XCTAssertEqual(result.replacements[0].rawFields["NAME"], "Edited Name")
        XCTAssertEqual(result.deletions.count, 1)
        XCTAssertEqual(result.deletions[0].call, "W1AW")
        XCTAssertEqual(result.deletions[0].qsoDate, "20261213")
        XCTAssertEqual(result.deletions[0].timeOn, "182433")
    }

    func testDeletePacketWithoutTimestampSkipped() {
        let result = N1MMContactInfoParser().parse("<contactdelete><call>W1AW</call></contactdelete>")
        XCTAssertEqual(result.deletions.count, 0)
    }

    func testRumlogFlatContactReplaceYieldsReplacement() {
        // RUMlogNG edit, second datagram: flat contact data, no oldcall, no
        // nested contactinfo. The QSO timestamp stays the original contact
        // time, so the replacement matches the known entry by call + time.
        let xml = """
        <contactreplace>
        <contestname>Rag Chewing</contestname>
        <timestamp>2026-12-14 10:28:27</timestamp>
        <mycall>PT7MS/M</mycall>
        <band>14</band>
        <txfreq>1421000</txfreq>
        <mode>SSB</mode>
        <call>F/HB9HID</call>
        <countryprefix>F</countryprefix>
        <wpxprefix>F0</wpxprefix>
        <continent>Eu</continent>
        <snt>59</snt>
        <rcv>59</rcv>
        <gridsquare>JN24RU02TG</gridsquare>
        <my_gridsquare>HI06RG</my_gridsquare>
        <comment>hier steht was</comment>
        <qth>Col de Rousset</qth>
        <name>Meno</name>
        <power>High Power</power>
        <zone>14</zone>
        <IsOriginal>YES</IsOriginal>
        <StationName>mbp2023</StationName>
        <dxcc>227</dxcc>
        </contactreplace>
        """
        let result = N1MMContactInfoParser().parse(xml)
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.deletions.count, 0)
        XCTAssertEqual(result.replacements.count, 1)
        let record = result.replacements[0]
        XCTAssertEqual(record.call, "F/HB9HID")
        XCTAssertEqual(record.qsoDate, "20261214")
        XCTAssertEqual(record.timeOn, "102827")
        XCTAssertEqual(record.band, "20m")
        XCTAssertEqual(record.mode, "SSB")
        XCTAssertEqual(record.rawFields["FREQ"], "14.21000")
        XCTAssertEqual(record.rawFields["GRIDSQUARE"], "JN24RU02TG")
        XCTAssertEqual(record.rawFields["COMMENT"], "hier steht was")
        XCTAssertEqual(record.rawFields["STATION_CALLSIGN"], "PT7MS/M")
        XCTAssertNil(record.rawFields["APP_PT7MS_N1MMID"])
    }

    func testBareContactReplaceAnnouncementIgnored() {
        let result = N1MMContactInfoParser().parse("<contactreplace>YES</contactreplace>")
        XCTAssertTrue(result.records.isEmpty)
        XCTAssertTrue(result.replacements.isEmpty)
        XCTAssertTrue(result.deletions.isEmpty)
    }

    func testRumlogContactDeleteWithReplaceHintYieldsDeletion() {
        // RUMlogNG edit, first datagram: the OLD contact plus a nested
        // <contactreplace>YES</contactreplace> hint, which must not swallow
        // the deletion.
        let xml = """
        <contactdelete>
        <timestamp>2026-12-14 10:28:27</timestamp>
        <call>F/HB9HID</call>
        <band>14</band>
        <mode>SSB</mode>
        <dxcc>227</dxcc>
        <StationName>mbp2023</StationName>
        <contactreplace>YES</contactreplace>
        </contactdelete>
        """
        let result = N1MMContactInfoParser().parse(xml)
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.replacements.count, 0)
        XCTAssertEqual(result.deletions.count, 1)
        XCTAssertEqual(result.deletions[0].call, "F/HB9HID")
        XCTAssertEqual(result.deletions[0].qsoDate, "20261214")
        XCTAssertEqual(result.deletions[0].timeOn, "102827")
    }

    func testForeignRootDoesNotMatchContactTypes() {
        // Prefix-overlap guard: contactreplace is not mistaken for contactinfo
        // material and vice versa.
        let replace = "<contactreplace><oldcall>W1AW</oldcall><oldtimestamp>2026-12-13 18:24:33</oldtimestamp></contactreplace>"
        let result = N1MMContactInfoParser().parse(replace)
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.replacements.count, 0)
        XCTAssertEqual(result.deletions.count, 1)
    }

    // MARK: - Malformed-skip accounting (bridge log attribution)

    func testMalformedSkippedCountsBrokenBlocksAndBadDeletes() {
        let brokenXML = "<contactinfo><call>W1AW</bogus></contactinfo>"
        let badDelete = "<contactdelete><call>W1AW</call><timestamp>not-a-time</timestamp></contactdelete>"
        let result = N1MMContactInfoParser().parse(brokenXML + badDelete)
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.deletions.count, 0)
        XCTAssertEqual(result.malformedSkipped, 2)
    }

    func testMalformedSkippedIsZeroForCleanTraffic() {
        // The bare <contactreplace>YES</contactreplace> announcement is a
        // legitimate packet shape, not a skip — it must not be counted.
        let result = N1MMContactInfoParser().parse(docsPacket + "<contactreplace>YES</contactreplace>")
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.malformedSkipped, 0)
    }
}
