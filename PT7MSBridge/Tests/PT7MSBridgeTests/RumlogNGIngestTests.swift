import XCTest
@testable import PT7MSBridge

/// Tests for the SaveAdif colorcode injection (design doc "Colorcode",
/// 31.12.2026): the field rides inside every record before `<EOR>`;
/// 0 leaves the ADIF untouched (RL's default rendering).
@MainActor
final class RumlogNGIngestTests: XCTestCase {

    private let record = "<call:6>HB9HID <qso_date:8>20261231 <time_on:6>132028 <band:3>40m <mode:3>SSB <EOR>\n"

    func testZeroLeavesAdifUntouched() {
        XCTAssertEqual(RumlogNGIngest.injectColorcode(record, 0), record)
    }

    func testColorcodeRidesBeforeEveryEOR() {
        let two = record + record
        let result = RumlogNGIngest.injectColorcode(two, 5)
        // Reversing the injection restores the input — every record got
        // exactly one field before its <EOR>.
        XCTAssertEqual(
            result.replacingOccurrences(of: "<app_rumlog_colorcode:1>5 <EOR>", with: "<EOR>"),
            two)
        XCTAssertEqual(
            result.components(separatedBy: "<app_rumlog_colorcode:1>5").count - 1,
            2)
    }
}
