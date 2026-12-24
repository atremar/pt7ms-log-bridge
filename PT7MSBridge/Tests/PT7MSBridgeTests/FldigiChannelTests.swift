import XCTest
@testable import PT7MSBridge

final class FldigiChannelTests: XCTestCase {

    // MARK: - Content-identity empty guard (C-10)

    @MainActor
    func testIsSafeToEmptyRequiresIdenticalTextAndEmptyFragment() {
        let text = "<call:4>W1AW<qso_date:8>20261214<eor>"
        // Identical text and no tail fragment: safe to empty.
        XCTAssertTrue(FldigiChannel.isSafeToEmpty(
            readText: text, fragmentEmpty: true, currentText: text))
        // Changed content after the read: any writer activity blocks.
        XCTAssertFalse(FldigiChannel.isSafeToEmpty(
            readText: text, fragmentEmpty: true, currentText: text + "<call:4>K1"))
        // Incomplete tail record: the fragment is handed to the next poll.
        XCTAssertFalse(FldigiChannel.isSafeToEmpty(
            readText: text, fragmentEmpty: false, currentText: text))
        // Emptied-source edge: read saw content, the file is now empty.
        XCTAssertFalse(FldigiChannel.isSafeToEmpty(
            readText: text, fragmentEmpty: true, currentText: ""))
    }
}
