import XCTest
@testable import PT7MSBridge

/// The rival-uploader conflict gate: offers must not reach a target while
/// the gate reports QSO Upload Utility running, and pending records must
/// re-offer once the conflict clears (same harness style as
/// FanoutEngineTests — injectable channel callback, recording TX double).
@MainActor
final class FanoutConflictGateTests: XCTestCase {
    private var tempFile: URL!

    override func setUp() {
        super.setUp()
        tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("fanout-conflict-test-\(UUID().uuidString).json")
        // Keep the UDP listener out of the test (same as the engine tests).
        SettingsStore.shared.update(AppSettings.default.with(udpEnabled: false))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempFile)
        super.tearDown()
    }

    private func record(_ call: String) -> AdifRecord {
        AdifRecord(call: call, qsoDate: "20261224", timeOn: "182400",
                   band: "20m", mode: "FT8", rawFields: ["STATION_CALLSIGN": "PT7MS"])
    }

    /// A recording target that is always enabled.
    private func target(_ tx: RecordingTX) -> FanoutEngine.FanoutTarget {
        FanoutEngine.FanoutTarget(id: "fake", displayName: "Fake", tx: tx,
                                  isEnabled: { _ in true }, supportsDeletes: false,
                                  credentialsLabel: "API key", retryDelay: 60)
    }

    func testConflictGateBlocksOffers() {
        let fake = RecordingTX()
        let fakeTarget = target(fake)
        let channel = UdpBroadcastChannel.n1mmFanoutListener()
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempFile),
                                  channel: channel, targets: [fakeTarget])
        engine.conflictGate = { "QSO Upload Utility is running" }
        engine.start()

        channel.onRecords?([record("HB9ABC")], .n1mmContact)

        XCTAssertTrue(fake.sentCalls.isEmpty,
                      "the conflict gate must keep the record from the target")
        XCTAssertEqual(fakeTarget.lastGateMessage,
                       "Fake upload waiting (QSO Upload Utility is running): 1 pending")
    }

    func testConflictClearedReoffersPending() {
        let fake = RecordingTX()
        let fakeTarget = target(fake)
        let channel = UdpBroadcastChannel.n1mmFanoutListener()
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempFile),
                                  channel: channel, targets: [fakeTarget])
        engine.conflictGate = { "QSO Upload Utility is running" }
        engine.start()

        channel.onRecords?([record("HB9ABC")], .n1mmContact)
        XCTAssertTrue(fake.sentCalls.isEmpty)

        // The rival uploader quits: the gate lifts and the monitor callback
        // (wired to conflictCleared) drains the pending record.
        engine.conflictGate = nil
        engine.conflictCleared()

        XCTAssertEqual(fake.sentCalls, ["HB9ABC"])
        XCTAssertNil(fakeTarget.lastGateMessage)
    }
}

/// Test double: records every offered batch, no network (file-private
/// twin of the one in FanoutEngineTests.swift).
@MainActor
private final class RecordingTX: CloudTXChannel {
    let id = "fake"
    var onEvent: ((TXUploadEvent) -> Void)?
    var shouldUpload: ((AdifRecord) -> Bool)?
    var remoteIDProvider: ((AdifRecord) -> String?)?
    private(set) var sentCalls: [String] = []

    func send(_ records: [AdifRecord]) throws {
        sentCalls.append(contentsOf: records.map(\.call))
    }

    func reset() {}
}
