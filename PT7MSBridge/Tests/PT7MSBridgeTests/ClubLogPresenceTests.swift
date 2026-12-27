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
        let built = ClubLogTX.queryBody(records: [record("VK0IR")])
        let body = try XCTUnwrap(built.data)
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

    func testQueryBodySkipsRecordsWithoutParsableTime() {
        let built = ClubLogTX.queryBody(records: [record("VK0IR", time: "bogus")])
        XCTAssertNil(built.data, "a record without a QSO time gets no filter")
        XCTAssertEqual(built.reason, "no parsable QSO time in the batch (calls: VK0IR)")
    }

    // MARK: - Batch upload (26.12.2026)

    @MainActor
    func testBatchBodyBuildsOneItemPerRecord() throws {
        let a = record("HB9ABC")
        let b = record("HB9DEF")
        let body = try XCTUnwrap(ClubLogTX.batchBody(records: [a, b]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let qsos = try XCTUnwrap(json["qsos"] as? [[String: Any]])
        XCTAssertEqual(qsos.count, 2)
        XCTAssertEqual(qsos[0]["call"] as? String, a.rawFields["STATION_CALLSIGN"] ?? "")
        XCTAssertEqual(qsos[0]["adif"] as? String, a.adifText)
        XCTAssertEqual(qsos[1]["adif"] as? String, b.adifText)
    }

    @MainActor
    func testBatchBodyEmptyRecordsYieldsNil() {
        XCTAssertNil(ClubLogTX.batchBody(records: []))
    }

    @MainActor
    func testParseBatchResponseReadsPerItemResults() {
        let body = Data("""
        {"results":[{"status":"created","qsoid":3354560003},{"status":"duplicate"},{"status":"rejected","message":"bad band"}]}
        """.utf8)
        let results = ClubLogTX.parseBatchResponse(body)
        XCTAssertEqual(results?.count, 3)
        XCTAssertEqual(results?[0].status, "created")
        XCTAssertEqual(results?[0].qsoid, 3354560003)
        XCTAssertEqual(results?[1].status, "duplicate")
        XCTAssertNil(results?[1].qsoid)
        XCTAssertEqual(results?[2].message, "bad band")
    }

    @MainActor
    func testParseBatchResponseNilOnWrongShape() {
        XCTAssertNil(ClubLogTX.parseBatchResponse(Data("{".utf8)))
        XCTAssertNil(ClubLogTX.parseBatchResponse(Data("{\"results\":[]}".utf8)))
    }

    // MARK: - Live-verified response shape (26.12.2026)

    /// The query answer carries the contact time under `qsodate` and the
    /// band as the meter number ("40") — both live-verified.
    @MainActor
    func testQueryResponseReadsQsodateAndBuildsCandidate() {
        let body = Data("""
        {"results":[{"filter":{"dxcall":"HB9HID/M"},"qsos":[{"qsoid":3354560003,"dxcall":"HB9HID/M","qsodate":"2026-12-26T23:31:18Z","band":"40","mode":"SSB"}]}]}
        """.utf8)
        let answers = ClubLogTX.parseQueryResponse(body, records: [record("HB9HID/M")])
        XCTAssertNotNil(answers)
        XCTAssertEqual(answers?.count, 1)
        let candidate = answers?.first?.candidates.first
        XCTAssertEqual(candidate?.qsoDate, "20261226")
        XCTAssertEqual(candidate?.timeOn, "233118")
        XCTAssertEqual(candidate?.band, "40")
    }

    @MainActor
    func testBandsMatchToleratesMeterNumberShape() {
        XCTAssertTrue(ClubLogTX.bandsMatch("40", "40m"))
        XCTAssertTrue(ClubLogTX.bandsMatch("40m", "40"))
        XCTAssertTrue(ClubLogTX.bandsMatch("40m", "40M"))
        XCTAssertTrue(ClubLogTX.bandsMatch("70cm", "70cm"))
        // No false match across the meter-number boundary: "70cm" must
        // never equal a plain "70" (that would be 70 m).
        XCTAssertFalse(ClubLogTX.bandsMatch("70cm", "70"))
        XCTAssertFalse(ClubLogTX.bandsMatch("20m", "40m"))
    }

    @MainActor
    func testClassifyQueryToleratesMeterNumberBand() {
        let record = AdifRecord(call: "HB9HID/M", qsoDate: "20261226", timeOn: "233118",
                                band: "40m", mode: "SSB", rawFields: [:])
        let candidate = AdifRecord(call: "HB9HID/M", qsoDate: "20261226", timeOn: "233118",
                                   band: "40", mode: "SSB", rawFields: [:])
        let answers = [ClubLogTX.QueryAnswer(candidates: [candidate])]
        let results = ClubLogTX.classifyQuery(records: [record], answers: answers)
        XCTAssertEqual(results.first?.presence, .present)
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
