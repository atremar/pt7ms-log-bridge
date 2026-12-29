import XCTest
@testable import PT7MSBridge

/// Pure mapping tests for the QRZ Logbook TX channel's INSERT classification
/// (QrzLogbookTX.insertEvent): no Keychain, no network — the parsed response
/// goes in, the upload event comes out. The FAIL branching is the point:
/// duplicates upload idempotently, server-side internal errors stay
/// retryable (pending + backoff), everything else fails the record.
@MainActor
final class QrzLogbookTXTests: XCTestCase {

    private func record(call: String = "HB9ABC") -> AdifRecord {
        var fields: [String: String] = [:]
        fields["STATION_CALLSIGN"] = "PT7MS"
        return AdifRecord(call: call, qsoDate: "20261226", timeOn: "182400",
                          band: "20m", mode: "FT8", rawFields: fields)
    }

    private func parsed(_ body: String) -> QrzResponse {
        QrzResponseParser.parse(body)
    }

    func testOkUploads() {
        XCTAssertEqual(QrzLogbookTX.insertEvent(
            for: parsed("RESULT=OK&LOGID=123&COUNT=1"), record: record()),
            .uploaded(record: record(), detail: nil, remoteID: nil))
    }

    func testReplaceUploadsWithDetail() {
        let event = QrzLogbookTX.insertEvent(
            for: parsed("RESULT=REPLACE&LOGID=123"), record: record())
        guard case .uploaded(_, let detail, _) = event else {
            return XCTFail("expected uploaded")
        }
        XCTAssertEqual(detail, "replaced an existing record")
    }

    func testDuplicateFailUploadsIdempotently() {
        let event = QrzLogbookTX.insertEvent(
            for: parsed("RESULT=FAIL&REASON="
                        + "duplicate record".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!),
            record: record())
        guard case .uploaded(_, let detail, _) = event else {
            return XCTFail("expected uploaded")
        }
        XCTAssertEqual(detail, "replaced an existing record")
    }

    func testInternalErrorFailStaysRetryable() {
        // Live repro 26.12.2026: a server-side internal error is not a
        // verdict on the record — it stays pending (retryableFailure),
        // the engine retries with backoff.
        let reason = "QRZ Internal Error: Unable to add QSO to database"
        let event = QrzLogbookTX.insertEvent(
            for: parsed("RESULT=FAIL&REASON=" + reason.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!),
            record: record())
        guard case .retryableFailure(_, let message, _) = event else {
            return XCTFail("expected retryableFailure")
        }
        XCTAssertEqual(message, reason)
    }

    func testOtherFailFailsTheRecord() {
        let event = QrzLogbookTX.insertEvent(
            for: parsed("RESULT=FAIL&REASON=invalid%20key"), record: record())
        guard case .recordFailed(_, let message) = event else {
            return XCTFail("expected recordFailed")
        }
        XCTAssertEqual(message, "invalid key")
    }

    func testAuthHaltsTheQueue() {
        let event = QrzLogbookTX.insertEvent(
            for: parsed("RESULT=AUTH&REASON=invalid%20key"), record: record())
        guard case .authHalt(let message) = event else {
            return XCTFail("expected authHalt")
        }
        XCTAssertEqual(message, "invalid key")
    }

    func testPartialAndUnknownFailTheRecord() {
        for body in ["RESULT=PARTIAL", "RESULT=WEIRD"] {
            let event = QrzLogbookTX.insertEvent(for: parsed(body), record: record())
            guard case .recordFailed = event else {
                return XCTFail("expected recordFailed for \(body)")
            }
        }
    }
}