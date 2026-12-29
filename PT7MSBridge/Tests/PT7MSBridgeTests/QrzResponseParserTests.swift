import XCTest
@testable import PT7MSBridge

final class QrzResponseParserTests: XCTestCase {

    // MARK: - Response parsing

    func testParseInsertOKResponse() {
        let response = QrzResponseParser.parse("RESULT=OK&LOGIDS=130877825&COUNT=1")
        XCTAssertEqual(response.result, .ok)
        XCTAssertEqual(response.logids, ["130877825"])
        XCTAssertEqual(response.count, 1)
        XCTAssertNil(response.reason)
    }

    func testParseSingularLogIDResponse() {
        // The docs' response table names LOGID (singular) for INSERT while the
        // example shows LOGIDS — both must yield the same parsed list.
        let response = QrzResponseParser.parse("RESULT=OK&LOGID=130877825&COUNT=1")
        XCTAssertEqual(response.result, .ok)
        XCTAssertEqual(response.logids, ["130877825"])
    }

    func testParseReplaceResponse() {
        let response = QrzResponseParser.parse("RESULT=REPLACE&LOGID=42&COUNT=1")
        XCTAssertEqual(response.result, .replace)
        XCTAssertEqual(response.logids, ["42"])
    }

    func testParseFailResponseWithEncodedReason() {
        let response = QrzResponseParser.parse("RESULT=FAIL&REASON=invalid%20key&COUNT=0")
        XCTAssertEqual(response.result, .fail)
        XCTAssertEqual(response.reason, "invalid key")
        XCTAssertEqual(response.count, 0)
    }

    func testParseFetchEmptyViewQuirk() {
        // Live capture 26.12.2026: a FETCH filter that matches nothing
        // answers RESULT=FAIL&COUNT=0 without a reason — the empty-view
        // shape the presence check and the delete path treat as "nothing
        // there", not as an error.
        let response = QrzResponseParser.parse("RESULT=FAIL&COUNT=0")
        XCTAssertEqual(response.result, .fail)
        XCTAssertEqual(response.count, 0)
        XCTAssertNil(response.reason)
    }

    func testParseAuthResponse() {
        let response = QrzResponseParser.parse("RESULT=AUTH&REASON=subscription%20required")
        XCTAssertEqual(response.result, .auth)
        XCTAssertEqual(response.reason, "subscription required")
    }

    func testParseUnknownResult() {
        let response = QrzResponseParser.parse("RESULT=WEIRD")
        XCTAssertEqual(response.result, .unknown("WEIRD"))
    }

    func testParseMultipleLogids() {
        let response = QrzResponseParser.parse("RESULT=OK&LOGIDS=1,2,3")
        XCTAssertEqual(response.logids, ["1", "2", "3"])
    }

    func testParseEmptyBodyYieldsUnknown() {
        let response = QrzResponseParser.parse("")
        XCTAssertEqual(response.result, .unknown(""))
    }

    // MARK: - Duplicate reason heuristic

    func testDuplicateReasonMatchesCommonWordings() {
        XCTAssertTrue(QrzResponseParser.isDuplicateReason("duplicate record"))
        XCTAssertTrue(QrzResponseParser.isDuplicateReason("Already in logbook"))
        XCTAssertFalse(QrzResponseParser.isDuplicateReason("invalid key"))
        XCTAssertFalse(QrzResponseParser.isDuplicateReason(nil))
    }

    func testInternalErrorReasonMatchesReproWording() {
        // Live repro 26.12.2026 (wrong log stamp in the RUMlogNG export).
        XCTAssertTrue(QrzResponseParser.isInternalErrorReason(
            "QRZ Internal Error: Unable to add QSO to database"))
        XCTAssertTrue(QrzResponseParser.isInternalErrorReason("internal error"))
        XCTAssertFalse(QrzResponseParser.isInternalErrorReason("invalid key"))
        XCTAssertFalse(QrzResponseParser.isInternalErrorReason("duplicate record"))
        XCTAssertFalse(QrzResponseParser.isInternalErrorReason(nil))
    }

    // MARK: - Request body building

    func testInsertRequestBodyEncodesAdif() {
        let body = QrzResponseParser.insertRequestBody(
            apiKey: "ABCD-0A0B",
            adif: "<call:4>W1AW<qso_date:8>20261214<eor>"
        )
        XCTAssertTrue(body.hasPrefix("KEY=ABCD-0A0B&ACTION=INSERT&ADIF="))
        // Reserved characters of the form encoding must not appear raw.
        XCTAssertFalse(body.contains("<"))
        XCTAssertFalse(body.contains(">"))
        XCTAssertTrue(body.contains("%3Ccall%3A4%3E"))
        XCTAssertTrue(body.contains("%3Ceor%3E"))
    }

    func testInsertRequestBodyEncodesSpecialCharactersInKey() {
        let body = QrzResponseParser.insertRequestBody(apiKey: "a&b=c", adif: "<eor>")
        // The separator structure stays intact despite special characters.
        XCTAssertEqual(body.split(separator: "&").count, 3)
    }

    // MARK: - FETCH and DELETE

    func testParsePartialResult() {
        let response = QrzResponseParser.parse("RESULT=PARTIAL&LOGIDS=7,8&COUNT=1")
        XCTAssertEqual(response.result, .partial)
        XCTAssertEqual(response.logids, ["7", "8"])
    }

    func testParseFetchResponseWithAdif() {
        // ADIF data arrives percent-encoded; raw & or = inside would break the
        // pair structure of the response body.
        let body = "RESULT=OK&COUNT=1&ADIF=%3Ccall%3A4%3EW1AW%3Cqso_date%3A8%3E20261214%3Ceor%3E"
        let response = QrzResponseParser.parse(body)
        XCTAssertEqual(response.result, .ok)
        XCTAssertEqual(response.adif, "<call:4>W1AW<qso_date:8>20261214<eor>")
    }

    @MainActor
    func testParseFetchResponseWithHtmlEscapedAdif() {
        // Live capture 14.12.2026: qrz.com HTML-escapes the FETCH ADIF
        // ("&lt;call:6&gt;…"), so the raw body has no pair separator inside
        // the ADIF value and the split-on-& parser saw an empty ADIF.
        let body = "RESULT=OK&COUNT=1&ADIF=&lt;band:3&gt;20m\n" +
            "&lt;time_on:4&gt;1108\n" +
            "&lt;call:4&gt;HB9F\n" +
            "&lt;APP_QRZLOG_LOGID:6&gt;123456\n" +
            "&lt;EOR&gt;"
        let response = QrzResponseParser.parse(body)
        XCTAssertEqual(response.result, .ok)
        XCTAssertEqual(response.count, 1)
        XCTAssertEqual(response.adif,
                       "<band:3>20m\n<time_on:4>1108\n<call:4>HB9F\n<APP_QRZLOG_LOGID:6>123456\n<EOR>")
        // The escaped ADIF parses to a delete candidate with its LOGID.
        let candidates = AdifFormatParser.rawRecordFields(in: response.adif ?? "")
            .compactMap { QrzLogbookTX.fetchCandidate($0) }
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].call, "HB9F")
        XCTAssertEqual(candidates[0].rawFields["APP_QRZLOG_LOGID"], "123456")
    }

    func testAmpEntityIsDecodedLast() {
        let response = QrzResponseParser.parse("RESULT=OK&ADIF=%26amp%3Blt%3B")
        // "%26amp%3Blt%3B" decodes to "&amp;lt;" → "&lt;" (not "<").
        XCTAssertEqual(response.adif, "&lt;")
    }

    @MainActor
    func testFetchCandidateMatchNormalizesPrefix() {
        // qrz.com stores "F/HB9HID" as "HB9HID"; the exact match must
        // compare prefix-free.
        let candidate = AdifRecord(call: "HB9HID", qsoDate: "20261214", timeOn: "1108",
                                   band: "20m", mode: "SSB",
                                   rawFields: ["APP_QRZLOG_LOGID": "1"])
        let target = AdifRecord(call: "F/HB9HID", qsoDate: "20261214", timeOn: "110812",
                                band: "20m", mode: "SSB", rawFields: [:])
        XCTAssertTrue(QrzLogbookTX.matches(candidate, target))
        XCTAssertFalse(QrzLogbookTX.matches(candidate, AdifRecord(
            call: "HB9HID", qsoDate: "20261214", timeOn: "150000",
            band: "20m", mode: "SSB", rawFields: [:])))
        XCTAssertEqual(QrzLogbookTX.baseCall("F/HB9HID"), "HB9HID")
        XCTAssertEqual(QrzLogbookTX.baseCall("hb9f"), "HB9F")
    }

    func testFetchRequestBodyFormat() {
        let body = QrzResponseParser.fetchRequestBody(apiKey: "K1", call: "W1AW", qsoDate: "20261214")
        XCTAssertTrue(body.hasPrefix("KEY=K1&ACTION=FETCH&OPTION="))
        XCTAssertTrue(body.contains("CALL%3AW1AW"))
        XCTAssertTrue(body.contains("BETWEEN%3A2026-12-14%2B2026-12-14"))
        XCTAssertTrue(body.contains("TYPE%3AADIF"))
        XCTAssertTrue(body.contains("MAX%3A\(QrzResponseParser.fetchMaxResults)"))
        XCTAssertTrue(body.contains("AFTERLOGID%3A0"))
    }

    func testFetchRequestBodyPagesWithAfterLogID() {
        let body = QrzResponseParser.fetchRequestBody(apiKey: "K1", call: "W1AW", qsoDate: "20261214",
                                                      afterLogID: 123)
        XCTAssertTrue(body.contains("AFTERLOGID%3A123"))
    }

    func testDeleteRequestBody() {
        let body = QrzResponseParser.deleteRequestBody(apiKey: "K1", logids: ["11", "22"])
        XCTAssertEqual(body, "KEY=K1&ACTION=DELETE&LOGIDS=11%2C22")
    }

    func testIsoDayFormatting() {
        XCTAssertEqual(QrzResponseParser.isoDay("20261214"), "2026-12-14")
        XCTAssertEqual(QrzResponseParser.isoDay("garbage"), "garbage")
    }

    // MARK: - Fetch truncation (C-06)

    @MainActor
    func testIsFetchViewTruncatedSignalsCountMismatch() {
        // Consistent counts across collected pages: complete view.
        XCTAssertFalse(QrzLogbookTX.isFetchViewTruncated(collectedRawCount: 249, reportedCount: 249))
        XCTAssertFalse(QrzLogbookTX.isFetchViewTruncated(collectedRawCount: 0, reportedCount: nil))
        // Multi-page collection with matching total: complete.
        XCTAssertFalse(QrzLogbookTX.isFetchViewTruncated(collectedRawCount: 500, reportedCount: 500))
        // The server reported more records than the pages collected.
        XCTAssertTrue(QrzLogbookTX.isFetchViewTruncated(collectedRawCount: 10, reportedCount: 300))
        XCTAssertTrue(QrzLogbookTX.isFetchViewTruncated(collectedRawCount: 0, reportedCount: 3))
    }

    @MainActor
    func testNextFetchCursorIsHighestLogIDPlusOne() {
        let page: [[String: String]] = [
            ["CALL": "W1AW", "APP_QRZLOG_LOGID": "100"],
            ["CALL": "W1AW", "APP_QRZLOG_LOGID": "250"],
            ["CALL": "W1AW", "APP_QRZLOG_LOGID": "7"],
        ]
        XCTAssertEqual(QrzLogbookTX.nextFetchCursor(page), 251)
        // No LOGIDs on the page: nothing more to page through.
        XCTAssertNil(QrzLogbookTX.nextFetchCursor([["CALL": "W1AW"]]))
        XCTAssertNil(QrzLogbookTX.nextFetchCursor([]))
    }

    // MARK: - Single-pass entity decoding (C-29)

    func testDecodeUnknownEntityStaysLiteral() {
        let response = QrzResponseParser.parse("RESULT=OK&ADIF=%26nbsp%3Btext%26")
        // "&nbsp;" is not a known entity; the raw "&" literals survive.
        XCTAssertEqual(response.adif, "&nbsp;text&")
    }

    func testDecodeMixedEntitiesInOnePass() {
        let response = QrzResponseParser.parse(
            "RESULT=FAIL&REASON=%26quot%3Ba%26quot%3B%20%26lt%3Btag%26gt%3B%20%26%2339%3Bx%26apos%3B")
        XCTAssertEqual(response.reason, "\"a\" <tag> 'x'")
    }
}
