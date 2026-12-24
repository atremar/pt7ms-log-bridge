import XCTest
@testable import PT7MSBridge

/// Pure mapping tests for the Club Log TX channel (ClubLogTX.swift): log
/// selection, request body and HTTP response classification. No Keychain,
/// no network.
@MainActor
final class ClubLogTXTests: XCTestCase {

    private func record(call: String = "HB9ABC", station: String? = "PT7MS") -> AdifRecord {
        var fields: [String: String] = [:]
        if let station { fields["STATION_CALLSIGN"] = station }
        return AdifRecord(call: call, qsoDate: "20261213", timeOn: "182400",
                          band: "20m", mode: "FT8", rawFields: fields)
    }

    // MARK: - Log selection

    func testResolveCallUsesStationCallsign() {
        XCTAssertEqual(ClubLogTX.resolveCall(for: record()), .call("PT7MS"))
    }

    func testResolveCallHaltsWithoutStationCallsign() {
        let resolution = ClubLogTX.resolveCall(for: record(station: nil))
        guard case .halt(let message) = resolution else {
            return XCTFail("expected halt")
        }
        XCTAssertTrue(message.contains("STATION_CALLSIGN"))
    }

    // MARK: - Request body

    func testInsertBodyCarriesCallAndAdif() throws {
        let body = try XCTUnwrap(ClubLogTX.insertBody(callsign: "PT7MS", adif: "<CALL:6>HB9ABC<EOR>\n"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json["call"], "PT7MS")
        XCTAssertEqual(json["adif"], "<CALL:6>HB9ABC<EOR>\n")
    }

    // MARK: - Response classification

    func testCreatedUploads() {
        let body = Data(#"{"status":"created","qsoid":12345}"#.utf8)
        XCTAssertEqual(ClubLogTX.event(for: 201, body: body, retryAfter: nil, record: record()),
                       .uploaded(record: record(), detail: nil, remoteID: "12345"))
    }

    func testDuplicateAndUpdateUpload() {
        XCTAssertEqual(ClubLogTX.event(for: 200, body: Data(#"{"status":"duplicate"}"#.utf8),
                                       retryAfter: nil, record: record()),
                       .uploaded(record: record(), detail: nil, remoteID: nil))
        XCTAssertEqual(ClubLogTX.event(for: 200, body: Data(#"{"status":"updated"}"#.utf8),
                                       retryAfter: nil, record: record()),
                       .uploaded(record: record(), detail: nil, remoteID: nil))
    }

    func testDroppedContactIsNotASuccess() {
        // "If the message says the QSO was dropped, it was not kept."
        let event = ClubLogTX.event(for: 200, body: Data(#"{"status":"weird","message":"QSO dropped"}"#.utf8),
                                    retryAfter: nil, record: record())
        guard case .recordFailed(_, let message) = event else {
            return XCTFail("expected recordFailed")
        }
        XCTAssertEqual(message, "QSO dropped")
    }

    func testUnprocessableEntityFailsTheRecord() {
        // Error replies wrap the message (verified 23.12.2026):
        // {"error":{"code","message"}}.
        let event = ClubLogTX.event(for: 422, body: Data(#"{"error":{"code":"unprocessable","message":"invalid band"}}"#.utf8),
                                    retryAfter: nil, record: record())
        guard case .recordFailed(_, let message) = event else {
            return XCTFail("expected recordFailed")
        }
        XCTAssertEqual(message, "invalid band")
    }

    func testAuthStatusCodesHalt() {
        for code in [401, 403] {
            let event = ClubLogTX.event(for: code, body: Data("no access".utf8),
                                        retryAfter: nil, record: record())
            guard case .authHalt = event else {
                return XCTFail("expected authHalt for \(code)")
            }
        }
    }

    func testRateLimitRetriesWithHeader() {
        let event = ClubLogTX.event(for: 429, body: Data(), retryAfter: 300, record: record())
        guard case .retryableFailure(_, _, let retryAfter) = event else {
            return XCTFail("expected retryableFailure")
        }
        XCTAssertEqual(retryAfter, 300)
    }

    func testServerErrorRetries() {
        let event = ClubLogTX.event(for: 500, body: Data(), retryAfter: nil, record: record())
        guard case .retryableFailure = event else {
            return XCTFail("expected retryableFailure")
        }
    }

    // MARK: - Final status codes and ban (API rules, verified 23.12.2026)

    func testFinalStatusCodesFailTheRecord() {
        // 404/409 are final per the API rules ("do not send that request
        // again") — no retry.
        for code in [404, 409] {
            let event = ClubLogTX.event(for: code, body: Data(), retryAfter: nil, record: record())
            guard case .recordFailed = event else {
                return XCTFail("expected recordFailed for \(code)")
            }
        }
    }

    func testBanStopsWithoutRetry() {
        // 444: no body, connection closed — the queue must halt, not retry.
        let event = ClubLogTX.event(for: 444, body: Data(), retryAfter: nil, record: record())
        guard case .banned = event else {
            return XCTFail("expected banned")
        }
    }

    func testErrorMessageComesFromErrorBody() {
        // Error replies wrap the message: {"error":{"code","message"}}.
        let body = Data(#"{"error":{"code":"unauthorized","message":"token revoked"}}"#.utf8)
        let event = ClubLogTX.event(for: 401, body: body, retryAfter: nil, record: record())
        guard case .authHalt(let message) = event else {
            return XCTFail("expected authHalt")
        }
        XCTAssertEqual(message, "token revoked")
    }

    func testRateLimitReadsRetryAfterFromBody() {
        // 429 repeats the wait in error.details.retry_after when the
        // header is absent.
        let body = Data(#"{"error":{"code":"rate_limited","message":"slow down","details":{"retry_after":120}}}"#.utf8)
        let event = ClubLogTX.event(for: 429, body: body, retryAfter: nil, record: record())
        guard case .retryableFailure(_, _, let retryAfter) = event else {
            return XCTFail("expected retryableFailure")
        }
        XCTAssertEqual(retryAfter, 120)
    }

    func testUserAgentCarriesVersionAndCallsign() {
        // The version comes from the bundle (the project's marketing
        // version); the test pins the shape, not a version number.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        XCTAssertEqual(ClubLogTX.userAgent(for: "PT7MS"), "PT7MSBridge/\(version) (PT7MS)")
        XCTAssertEqual(ClubLogTX.userAgent(for: "HB9ABC"), "PT7MSBridge/\(version) (HB9ABC)")
    }

    // MARK: - qsoid retention (phase 2)

    func testCreatedReplyRetainsQsoid() {
        let body = Data(#"{"status":"created","qsoid":12345}"#.utf8)
        let event = ClubLogTX.event(for: 201, body: body, retryAfter: nil, record: record())
        XCTAssertEqual(event, .uploaded(record: record(), detail: nil, remoteID: "12345"))
    }

    func testTestModeNullQsoidIsNotRetained() {
        // Test-mode replies carry qsoid null — never an identifier.
        let body = Data(#"{"status":"created","qsoid":null,"test_mode":true,"message":"Test mode: parameters ok, nothing stored."}"#.utf8)
        let event = ClubLogTX.event(for: 201, body: body, retryAfter: nil, record: record())
        XCTAssertEqual(event, .uploaded(record: record(), detail: nil, remoteID: nil))
    }

    func testDuplicateReplyRetainsQsoidWhenPresent() {
        let body = Data(#"{"status":"duplicate","qsoid":98765}"#.utf8)
        let event = ClubLogTX.event(for: 200, body: body, retryAfter: nil, record: record())
        XCTAssertEqual(event, .uploaded(record: record(), detail: nil, remoteID: "98765"))
    }

    // MARK: - Delete classification (phase 2)

    func testDeleteConfirmed() {
        let event = ClubLogTX.deleteEvent(for: 200, body: Data(#"{"status":"deleted"}"#.utf8),
                                          retryAfter: nil, record: record())
        XCTAssertEqual(event, .deleted(record: record()))
    }

    func testDelete200WithoutStatusIsNoProof() {
        let event = ClubLogTX.deleteEvent(for: 200, body: Data(#"{"status":"weird"}"#.utf8),
                                          retryAfter: nil, record: record())
        guard case .deleteFailed = event else {
            return XCTFail("expected deleteFailed")
        }
    }

    func testDelete404IsIdempotentSuccess() {
        // Our own retained qsoid is not in a log of this account —
        // already gone.
        let event = ClubLogTX.deleteEvent(for: 404, body: Data(), retryAfter: nil, record: record())
        XCTAssertEqual(event, .deleted(record: record()))
    }

    func testDeleteAuthHalts() {
        let body = Data(#"{"error":{"code":"unauthorized","message":"token revoked"}}"#.utf8)
        let event = ClubLogTX.deleteEvent(for: 401, body: body, retryAfter: nil, record: record())
        guard case .authHalt(let message) = event else {
            return XCTFail("expected authHalt")
        }
        XCTAssertEqual(message, "token revoked")
    }

    func testDeleteRateLimitRetries() {
        let event = ClubLogTX.deleteEvent(for: 429, body: Data(), retryAfter: 120, record: record())
        guard case .deleteRetryable(_, _, let retryAfter) = event else {
            return XCTFail("expected deleteRetryable")
        }
        XCTAssertEqual(retryAfter, 120)
    }

    func testDeleteBanStops() {
        let event = ClubLogTX.deleteEvent(for: 444, body: Data(), retryAfter: nil, record: record())
        guard case .banned = event else {
            return XCTFail("expected banned")
        }
    }

    func testSendDeletesWithoutRetainedQsoidFailsWithInstructions() async {
        // Pre-phase-2 stock: no qsoid retained — the delete fails with
        // the SSOT instruction (re-save in the source logger).
        let tx = ClubLogTX()
        tx.tokenProvider = { "cl_test" }
        tx.remoteIDProvider = { _ in nil }
        let failed = expectation(description: "deleteFailed reported")
        tx.onEvent = { event in
            if case .deleteFailed(_, let message) = event {
                XCTAssertTrue(message.contains("re-save the QSO"))
                failed.fulfill()
            }
        }
        try? tx.sendDeletes([record()])
        await fulfillment(of: [failed], timeout: 5)
    }
}
