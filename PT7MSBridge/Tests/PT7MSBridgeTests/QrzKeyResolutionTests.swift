import XCTest
@testable import PT7MSBridge

/// Key-per-callsign resolution for the qrz.com TX channel. Pure logic tests:
/// the provider is injected, so neither the Keychain nor the network is
/// touched. The uppercase fold itself lives in KeychainStore (real Keychain,
/// intentionally untested).
final class QrzKeyResolutionTests: XCTestCase {

    @MainActor
    private func record(call: String, stationCallsign: String?) -> AdifRecord {
        var fields: [String: String] = [:]
        if let stationCallsign { fields["STATION_CALLSIGN"] = stationCallsign }
        return AdifRecord(call: call, qsoDate: "20261215", timeOn: "200000",
                          band: "20m", mode: "PSK", rawFields: fields)
    }

    @MainActor
    func testCallsignPicksItsOwnKey() {
        // Two callsigns, two keys: each record resolves to its own logbook
        // key, and the provider receives the callsign verbatim (suffixes
        // like PT7MS/M are valid calls, no normalization).
        var requested: [String] = []
        let keys: [String: String] = ["PT7MS/M": "keyA", "PU2MENO": "keyB"]
        let provider: (String) -> String? = { callsign in
            requested.append(callsign)
            return keys[callsign]
        }

        let a = QrzLogbookTX.resolveKey(for: record(call: "HB9HID", stationCallsign: "PT7MS/M"),
                                        provider: provider)
        let b = QrzLogbookTX.resolveKey(for: record(call: "PY2ABC", stationCallsign: "PU2MENO"),
                                        provider: provider)
        XCTAssertEqual(a, .key("keyA"))
        XCTAssertEqual(b, .key("keyB"))
        XCTAssertEqual(requested, ["PT7MS/M", "PU2MENO"])
    }

    @MainActor
    func testMissingKeyForCallsignHaltsWithReason() {
        let result = QrzLogbookTX.resolveKey(
            for: record(call: "HB9HID", stationCallsign: "PT7MS/M"),
            provider: { _ in nil })
        guard case .halt(let message) = result else {
            return XCTFail("expected halt")
        }
        XCTAssertTrue(message.contains("No qrz.com API key for STATION_CALLSIGN PT7MS/M"))
    }

    @MainActor
    func testRecordWithoutStationCallsignHaltsWithReason() {
        let result = QrzLogbookTX.resolveKey(
            for: record(call: "HB9HID", stationCallsign: nil),
            provider: { _ in "keyA" })
        guard case .halt(let message) = result else {
            return XCTFail("expected halt")
        }
        XCTAssertTrue(message.contains("no STATION_CALLSIGN"))
    }

    @MainActor
    func testEmptyStationCallsignHaltsLikeMissing() {
        let result = QrzLogbookTX.resolveKey(
            for: record(call: "HB9HID", stationCallsign: ""),
            provider: { _ in "keyA" })
        guard case .halt = result else {
            return XCTFail("expected halt")
        }
    }

    @MainActor
    func testEmptyKeyCountsAsMissing() {
        let result = QrzLogbookTX.resolveKey(
            for: record(call: "HB9HID", stationCallsign: "PT7MS/M"),
            provider: { _ in "  " })
        guard case .halt(let message) = result else {
            return XCTFail("expected halt")
        }
        XCTAssertTrue(message.contains("No qrz.com API key"))
    }
}
