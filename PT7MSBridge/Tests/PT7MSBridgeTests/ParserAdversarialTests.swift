import XCTest
@testable import PT7MSBridge

// MARK: - ADIF parser

/// Adversarial input for the ADIF parser (Three-Pass security follow-up):
/// corrupt length specifiers, broken tags, multibyte truncation, embedded
/// `<eor>`, binary garbage and oversized corpora. The contract under hostile
/// input: never crash, never hang, and never emit a record the documented
/// guards (minimum fields, band derivation) would have to reject.
final class AdifParserAdversarialTests: XCTestCase {

    private let parser = AdifFormatParser()

    /// Required-field prefix without MODE, so individual tests can append a
    /// deliberately corrupted field and observe the effect on the record.
    private let prefix = "<CALL:6>HB9ABC<QSO_DATE:8>20261212<TIME_ON:6>143500<BAND:3>20m"

    func testCorruptLengthOverrunSkipsRecordWithoutHang() {
        // Length claims far more bytes than remain — the scanner must stop,
        // the record loses MODE and is skipped as a whole.
        let result = parser.parse(prefix + "<MODE:999999999>FT8<EOR>")
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.trailingFragment, "")
    }

    func testNegativeLengthStopsScanButKeepsRecordFields() {
        // A negative length is rejected before any byte is consumed; fields
        // scanned before it survive, so the record still parses.
        let result = parser.parse(prefix + "<MODE:3>FT8<COMMENT:-1>bad<EOR>")
        XCTAssertEqual(result.records.count, 1)
        XCTAssertNil(result.records[0].rawFields["COMMENT"])
    }

    func testGarbageLengthSpecifierSkipsRecord() {
        XCTAssertEqual(parser.parse(prefix + "<MODE:3x>FT8<EOR>").records.count, 0)
        XCTAssertEqual(parser.parse(prefix + "<MODE:>FT8<EOR>").records.count, 0)
    }

    func testUnterminatedTagsYieldNoRecordAndKeepFragment() {
        let unterminated = parser.parse("<CALL")
        XCTAssertEqual(unterminated.records.count, 0)
        XCTAssertEqual(unterminated.trailingFragment, "<CALL")

        // A tag without a length specifier breaks the scanner even when an
        // <EOR> follows — the record is skipped, nothing is fabricated.
        let noColon = parser.parse("<CALL>HB9<EOR>")
        XCTAssertEqual(noColon.records.count, 0)
        XCTAssertEqual(noColon.trailingFragment, "")
    }

    func testEmptyAndWhitespaceOnlyInputYieldNothing() {
        for text in ["", "   \n\t  "] {
            let result = parser.parse(text)
            XCTAssertEqual(result.records.count, 0)
            XCTAssertEqual(result.trailingFragment, "")
        }
    }

    func testEorOnlyInputYieldsNoRecord() {
        let result = parser.parse("<EOR>")
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.trailingFragment, "")
    }

    func testTruncatedMultibyteValueDecodesLeniently() {
        // Length 1 cuts inside the two-byte "ü" (C3 BC): the lone C3 decodes
        // as replacement character and the following bytes/fields stay intact.
        let result = parser.parse(
            prefix + "<MODE:3>FT8<COMMENT:1>üab<EOR>")
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].rawFields["COMMENT"], "\u{FFFD}")
        XCTAssertEqual(result.records[0].call, "HB9ABC")
    }

    func testEmbeddedEorInFieldValueTruncatesRecordAtThatPoint() {
        // Accepted limitation: the EOR search is text-level, so a value that
        // itself contains "<eor>" ends the record there. The truncated record
        // (without COMMENT) still parses; no corruption beyond that point.
        let result = parser.parse(prefix + "<MODE:3>FT8<COMMENT:5><eor><EOR>")
        XCTAssertEqual(result.records.count, 1)
        XCTAssertNil(result.records[0].rawFields["COMMENT"])
    }

    func testInvalidUtf8AndNullBytesAroundRecordAreIgnored() {
        // Raw invalid bytes survive as replacement characters after String
        // decoding; neither they nor null bytes may corrupt field scanning.
        let garbage = String(decoding: [UInt8](repeating: 0xFF, count: 64), as: UTF8.self)
            + String(repeating: "\u{0000}", count: 16)
        let record = "<CALL:6>HB9ABC<QSO_DATE:8>20261212<TIME_ON:6>143500<BAND:3>20m<MODE:3>FT8<EOR>"
        let result = parser.parse(garbage + record + garbage)
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].call, "HB9ABC")
    }

    func testNonNumericAndNegativeFrequencyYieldNoBandAndNoRecord() {
        // Band derivation from FREQ must not guess: garbage and out-of-range
        // values leave BAND empty, and the no-band guard rejects the record.
        XCTAssertEqual(parser.parse(
            "<CALL:6>HB9ABC<QSO_DATE:8>20261212<TIME_ON:6>143500<MODE:3>FT8<FREQ:4>abcd<EOR>"
        ).records.count, 0)
        XCTAssertEqual(parser.parse(
            "<CALL:6>HB9ABC<QSO_DATE:8>20261212<TIME_ON:6>143500<MODE:3>FT8<FREQ:2>-5<EOR>"
        ).records.count, 0)
    }

    func testHugeCorpusParsesCompletely() {
        // 5000 records: O(n) scan contract, no quadratic blowup, no truncation.
        let adif = (0..<5000).map { i in
            "<CALL:5>CALL\(i % 10)<QSO_DATE:8>20261212<TIME_ON:6>15000\(i % 10)<BAND:3>20m<MODE:3>FT8<EOR>"
        }.joined()
        XCTAssertEqual(parser.parse(adif).records.count, 5000)
    }
}

// MARK: - N1MM datagram parser

/// Adversarial input for the N1MM UDP parser: broken XML, entity payloads,
/// duplicate elements, mixed datagrams, oversized packets. Every hostile
/// datagram must be skipped or parsed cleanly — never crash, never invent a
/// record or deletion that the packet does not document.
final class N1MMParserAdversarialTests: XCTestCase {

    private let parser = N1MMContactInfoParser()

    private func contact(call: String, timestamp: String = "2026-12-13 18:24:33") -> String {
        "<contactinfo><timestamp>\(timestamp)</timestamp><mode>CW</mode>"
            + "<band>20m</band><call>\(call)</call></contactinfo>"
    }

    func testUnclosedBlockYieldsNothing() {
        // No closing </contactinfo> — the block regex finds nothing at all,
        // which is the intended first line of defense against broken XML.
        let result = parser.parse(
            "<contactinfo><call>W1AW<timestamp>2026-12-13 18:24:33</timestamp><mode>CW</mode>")
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.trailingFragment, "")
    }

    func testMismatchedInnerTagSkipsBlock() {
        // Block delimiters are intact but the inner XML is broken — XMLParser
        // must fail cleanly and the block be dropped.
        let result = parser.parse("<contactinfo><call>W1AW</bogus></contactinfo>")
        XCTAssertEqual(result.records.count, 0)
        XCTAssertEqual(result.trailingFragment, "")
    }

    func testEntityEncodedCallIsPassedThroughDecoded() {
        // XML entities in the payload are decoded by XMLParser; the raw text
        // then flows into the record like any other callsign value.
        let result = parser.parse(contact(call: "&lt;script&gt;alert(1)&lt;/script&gt;"))
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].call, "<script>alert(1)</script>")
    }

    func testDuplicateElementsLastValueWins() {
        let xml = "<contactinfo><timestamp>2026-12-13 18:24:33</timestamp>"
            + "<mode>CW</mode><band>20m</band>"
            + "<call>W1AW</call><call>K1TTT</call></contactinfo>"
        let result = parser.parse(xml)
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].call, "K1TTT")
    }

    func testMixedDatagramRoutesIndependently() {
        // One UDP body carrying a foreign broadcast, a contact and a delete:
        // each root type is extracted and routed on its own.
        let body = "<RadioInfo><Freq>14210000</Freq></RadioInfo>"
            + contact(call: "W1AW")
            + "<contactdelete><call>W1AW</call>"
            + "<timestamp>2026-12-13 18:24:33</timestamp></contactdelete>"
        let result = parser.parse(body)
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].call, "W1AW")
        XCTAssertEqual(result.deletions.count, 1)
    }

    func testUppercaseRootParses() {
        let xml = "<CONTACTINFO><timestamp>2026-12-13 18:24:33</timestamp>"
            + "<mode>CW</mode><band>20m</band><call>W1AW</call></CONTACTINFO>"
        let result = parser.parse(xml)
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].call, "W1AW")
    }

    func testDeleteWithGarbageTimestampIsSkipped() {
        let result = parser.parse(
            "<contactdelete><call>W1AW</call><timestamp>not-a-time</timestamp></contactdelete>")
        XCTAssertEqual(result.deletions.count, 0)
    }

    func testDeleteBandGarbagePassesThroughAsInformational() {
        // The deletion band is best-effort and not used for matching, so an
        // unparsable value rides along instead of rejecting the deletion.
        let result = parser.parse(
            "<contactdelete><call>W1AW</call>"
            + "<timestamp>2026-12-13 18:24:33</timestamp>"
            + "<band>not-a-band</band></contactdelete>")
        XCTAssertEqual(result.deletions.count, 1)
        XCTAssertEqual(result.deletions[0].band, "not-a-band")
        XCTAssertEqual(result.deletions[0].qsoDate, "20261213")
        XCTAssertEqual(result.deletions[0].timeOn, "182433")
    }

    func testHugeDatagramWithJunkElementsParses() {
        var xml = "<contactinfo><timestamp>2026-12-13 18:24:33</timestamp>"
            + "<mode>CW</mode><band>20m</band><call>W1AW</call>"
        for i in 0..<500 {
            xml += "<x\(i)>v\(i)</x\(i)>"
        }
        xml += "</contactinfo>"
        let result = parser.parse(xml)
        XCTAssertEqual(result.records.count, 1)
        XCTAssertEqual(result.records[0].call, "W1AW")
    }
}

// MARK: - QRZ response parser

/// Adversarial input for the QRZ Logbook response parser: bodies without
/// pairs, malformed percent-encoding, ADIF values that swallow the rest of
/// the body, and a large percent-encoded FETCH payload.
final class QrzParserAdversarialTests: XCTestCase {

    func testBodyWithoutPairsYieldsUnknown() {
        let response = QrzResponseParser.parse("garbage-without-pairs")
        XCTAssertEqual(response.result, .unknown(""))
    }

    func testEmptyResultValueYieldsUnknown() {
        XCTAssertEqual(QrzResponseParser.parse("RESULT=").result, .unknown(""))
    }

    func testNonNumericCountIsNil() {
        let response = QrzResponseParser.parse("RESULT=OK&COUNT=abc")
        XCTAssertEqual(response.result, .ok)
        XCTAssertNil(response.count)
    }

    func testAdifValueSwallowsRestOfBody() {
        // Contract: the FETCH ADIF value is always the last parameter. A body
        // that violates this loses everything after ADIF= — documented both
        // ways (RESULT before ADIF is kept, RESULT after ADIF is lost).
        let first = QrzResponseParser.parse("RESULT=OK&ADIF=%3Ceor%3E&COUNT=1")
        XCTAssertEqual(first.result, .ok)
        XCTAssertNil(first.count)
        XCTAssertEqual(first.adif, "<eor>&COUNT=1")

        let second = QrzResponseParser.parse("ADIF=%3Ceor%3E&RESULT=OK")
        XCTAssertEqual(second.result, .unknown(""))
        XCTAssertEqual(second.adif, "<eor>&RESULT=OK")
    }

    func testTrailingAmpersandIsIgnored() {
        let response = QrzResponseParser.parse("RESULT=OK&COUNT=1&")
        XCTAssertEqual(response.result, .ok)
        XCTAssertEqual(response.count, 1)
    }

    func testInvalidPercentEncodingFallsBackToRawValue() {
        // "%ZZ" has no valid percent-decoding; the raw text must survive as
        // the value instead of crashing or producing an empty string.
        let response = QrzResponseParser.parse("RESULT=%ZZ")
        XCTAssertEqual(response.result, .unknown("%ZZ"))
    }

    func testHugePercentEncodedAdifRoundTrips() {
        // A large FETCH payload (1000 records): percent-decoding and the
        // single-pass HTML entity decoder (C-29) must round-trip it losslessly.
        var adif = ""
        for i in 0..<1000 {
            adif += "<call:5>W\(i % 10)ABC<qso_date:8>20261214<eor>"
        }
        let encoded = adif.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? adif
        let response = QrzResponseParser.parse("RESULT=OK&COUNT=1000&ADIF=" + encoded)
        XCTAssertEqual(response.result, .ok)
        XCTAssertEqual(response.count, 1000)
        XCTAssertEqual(response.adif, adif)
        XCTAssertEqual(AdifFormatParser.rawRecordFields(in: response.adif ?? "").count, 1000)
    }
}
