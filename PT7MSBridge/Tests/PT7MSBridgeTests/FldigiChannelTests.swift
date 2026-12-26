import XCTest
@testable import PT7MSBridge

final class FldigiChannelTests: XCTestCase {

    // MARK: - Content-identity empty guard (C-10)

    @MainActor
    func testRecoverWatcherCatchesUpOnCreatedFile() async throws {
        // T1.1 regression: fldigi creates log.adif with its first QSO while
        // the watcher is armed-but-absent — the recovery must read it (no
        // write event will fire for the creation content).
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".adif")
        let channel = FldigiChannel(path: url)
        let delivered = expectation(description: "records delivered")
        var records: [AdifRecord] = []
        channel.onRecords = { records = $0; delivered.fulfill() }
        channel.start()  // file absent: waiting state, re-arm retry scheduled
        try "<call:4>W1AW<qso_date:8>20261226<time_on:4>1200 <band:3>20m<mode:3>SSB<station_callsign:5>PT7MS<eor>"
            .write(to: url, atomically: true, encoding: .utf8)

        channel.recoverWatcher()

        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].call, "W1AW")
        channel.stop()
    }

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
