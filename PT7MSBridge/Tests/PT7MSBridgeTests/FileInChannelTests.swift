import XCTest
@testable import PT7MSBridge

/// The File In channel's two-step flow (design doc "Upload-Invariante",
/// the confirm variant): parsing only detects — the records wait for the
/// user's start, and nothing is dispatched before that click.
@MainActor
final class FileInChannelTests: XCTestCase {

    func testParsingDetectsWithoutDispatching() throws {
        let channel = FileInChannel()
        var states: [FileInChannel.State] = []
        var dispatched: [[AdifRecord]] = []
        channel.onState = { state, _, _ in states.append(state) }
        channel.onRecords = { records, _ in dispatched.append(records) }

        channel.processFile(at: try makeTempADIF())

        XCTAssertEqual(states.last, .detected(1))
        XCTAssertTrue(dispatched.isEmpty, "nothing flows before the user's start")
    }

    func testStartDispatchesLoadedRecordsAndKeepsThem() throws {
        let channel = FileInChannel()
        var states: [FileInChannel.State] = []
        var dispatched: [[AdifRecord]] = []
        channel.onState = { state, _, _ in states.append(state) }
        channel.onRecords = { records, _ in dispatched.append(records) }
        channel.processFile(at: try makeTempADIF())

        channel.startLoaded()

        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched[0].count, 1)
        XCTAssertEqual(dispatched[0][0].call, "HB9ABC")
        XCTAssertEqual(states.last, .idle)
        // The records stay loaded: a policy switch re-runs on the same
        // records without re-picking the file.
        channel.startLoaded()
        XCTAssertEqual(dispatched.count, 2)
    }

    func testNewFilePickReplacesPendingRecords() throws {
        let channel = FileInChannel()
        var dispatched: [[AdifRecord]] = []
        channel.onRecords = { records, _ in dispatched.append(records) }
        channel.processFile(at: try makeTempADIF(call: "HB9ABC"))
        channel.processFile(at: try makeTempADIF(call: "W1AW"))

        channel.startLoaded()

        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched[0][0].call, "W1AW", "the newer file pick wins")
    }

    func testProcessAndStartDispatchesImmediately() throws {
        // The watchfolder flow: the drop IS the start — parse and dispatch
        // in one step, no second click.
        let channel = FileInChannel()
        var dispatched: [[AdifRecord]] = []
        channel.onRecords = { records, _ in dispatched.append(records) }

        channel.processAndStart(at: try makeTempADIF())

        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched[0][0].call, "HB9ABC")
    }

    // MARK: - Helpers

    private func makeTempADIF(call: String = "HB9ABC") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".adif")
        let adif = """
        <call:\(call.count)>\(call)<qso_date:8>20241225<time_on:4>1430 \
        <band:3>20m<mode:3>SSB<station_callsign:5>PT7MS<eor>
        """
        try adif.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
