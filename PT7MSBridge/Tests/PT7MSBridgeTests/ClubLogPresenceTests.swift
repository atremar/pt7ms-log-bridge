import XCTest
@testable import PT7MSBridge

/// Clublog presence check (File-In Compare): request building, batching,
/// response decoding, classification and failure mapping. Pure mapping
/// tests — no network, no Keychain.
@MainActor
final class ClubLogPresenceTests: XCTestCase {

    private func record(_ call: String, date: String = "20260102",
                        time: String = "140300", station: String = "PT7MS",
                        band: String = "20m", mode: String = "CW") -> AdifRecord {
        AdifRecord(call: call, qsoDate: date, timeOn: time, band: band, mode: mode,
                   rawFields: ["STATION_CALLSIGN": station])
    }

    // MARK: - Request building

    func testQueryBodyBuildsOneFilterPerRecordWithTimeWindow() throws {
        let body = try XCTUnwrap(
            ClubLogTX.queryBody(records: [record("VK0IR")]))
        let json = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let filters = try XCTUnwrap(json["filters"] as? [[String: Any]])
        XCTAssertEqual(filters.count, 1)
        let filter = filters[0]
        XCTAssertEqual(filter["dxcall"] as? String, "VK0IR")
        XCTAssertEqual(filter["band"] as? String, "20m")
        XCTAssertEqual(filter["mode"] as? String, "CW")
        // 2026-01-02T14:03:00Z ± 5 min.
        XCTAssertEqual(filter["from"] as? String, "2026-01-02T13:58:00Z")
        XCTAssertEqual(filter["to"] as? String, "2026-01-02T14:08:00Z")
    }

    func testQueryBodySkipsRecordsWithoutParsableTime() throws {
        let body = ClubLogTX.queryBody(records: [record("VK0IR", time: "bogus")])
        XCTAssertNil(body, "a record without a QSO time gets no filter")
    }

    // MARK: - Response decoding

    private func queryResponse(qsos: [[String: Any]]) -> Data {
        let answer: [[String: Any]] = [["qsos": qsos]]
        return try! JSONSerialization.data(withJSONObject: answer)
    }

    func testParseQueryResponseDecodesArrayShape() throws {
        let body = queryResponse(qsos: [
            ["qsoid": 1, "dxcall": "VK0IR", "datetime": "2026-01-02T14:03:00Z",
             "band": "20m", "mode": "CW"],
        ])
        let answers = try XCTUnwrap(
            ClubLogTX.parseQueryResponse(body, records: [record("VK0IR")]))
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers[0].candidates.count, 1)
        XCTAssertEqual(answers[0].candidates[0].call, "VK0IR")
        XCTAssertEqual(answers[0].candidates[0].qsoDate, "20260102")
        XCTAssertEqual(answers[0].candidates[0].timeOn, "140300")
        XCTAssertFalse(answers[0].capped)
    }

    func testParseQueryResponseDecodesWrapperShape() throws {
        let wrapped: [String: Any] = [
            "results": [["qsos": [["qsoid": 7, "dxcall": "VK0IR",
                                   "datetime": "2026-01-02T14:03:00Z"]]]],
        ]
        let answers = try XCTUnwrap(
            ClubLogTX.parseQueryResponse(
                try JSONSerialization.data(withJSONObject: wrapped),
                records: [record("VK0IR")]))
        XCTAssertEqual(answers[0].candidates.first?.rawFields["APP_CLUBLOG_QSOID"], "7")
    }

    func testParseQueryResponseRejectsFilterCountMismatch() {
        // Two records, one filter answer — the mapping is ambiguous, the
        // caller must log the raw sample instead of guessing.
        let body = queryResponse(qsos: [])
        XCTAssertNil(ClubLogTX.parseQueryResponse(
            body, records: [record("VK0IR"), record("W1AW")]))
    }

    func testParseQueryResponseRejectsUnknownShape() {
        XCTAssertNil(ClubLogTX.parseQueryResponse(
            Data("{}".utf8), records: [record("VK0IR")]))
    }

    // MARK: - Classification

    func testClassifyQueryMarksPresentAndMissing() {
        let candidates = [record("VK0IR")]
        let answers = [ClubLogTX.QueryAnswer(candidates: candidates)]
        let results = ClubLogTX.classifyQuery(
            records: [record("VK0IR"), record("W1AW")],
            answers: [answers[0], ClubLogTX.QueryAnswer()])
        XCTAssertEqual(results[0].presence, .present)
        XCTAssertEqual(results[1].presence, .missing)
    }

    func testClassifyQueryToleratesTimeFormattingAndPrefixedCalls() {
        // "1403" vs "140300" and "F/VK0IR" vs "VK0IR" must match.
        let candidate = record("F/VK0IR", time: "1403")
        let answers = [ClubLogTX.QueryAnswer(candidates: [candidate])]
        let results = ClubLogTX.classifyQuery(
            records: [record("VK0IR")], answers: answers)
        XCTAssertEqual(results[0].presence, .present)
    }

    func testClassifyQueryCappedAnswerIsNotVerifiable() {
        let candidates = (0..<100).map { record("VK0IR\($0)") }
        let answers = [ClubLogTX.QueryAnswer(candidates: candidates, capped: true)]
        let results = ClubLogTX.classifyQuery(
            records: [record("VK0IR")], answers: answers)
        XCTAssertEqual(results[0].presence, .notVerifiable,
                       "a clipped view proves no absence")
    }

    // MARK: - Failure mapping

    func testQueryFailureMapsStatuses() {
        XCTAssertNil(ClubLogTX.queryFailure(
            statusCode: 200, body: Data(), retryAfter: nil))
        XCTAssertEqual(ClubLogTX.queryFailure(
            statusCode: 401, body: Data(), retryAfter: nil),
            "HTTP 401 — token rejected")
        let rateBody = Data("""
        {"error":{"code":"rate_limited","message":"Rate limited",
        "details":{"retry_after":60}}}
        """.utf8)
        XCTAssertEqual(ClubLogTX.queryFailure(
            statusCode: 429, body: rateBody, retryAfter: 60),
            "Rate limited")
        XCTAssertEqual(ClubLogTX.queryFailure(
            statusCode: 444, body: Data(), retryAfter: nil),
            "Clublog closed the connection (HTTP 444) — limit massively exceeded")
    }

    func testQueryFailurePrefersErrorMessage() {
        let body = Data("""
        {"error":{"code":"forbidden","message":"That callsign is not on this account"}}
        """.utf8)
        XCTAssertEqual(ClubLogTX.queryFailure(
            statusCode: 403, body: body, retryAfter: nil),
            "That callsign is not on this account")
    }
}
