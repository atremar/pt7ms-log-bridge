import XCTest
@testable import PT7MSBridge

/// Engine trigger tests (review fix 23.12.2026): a received QSO must be
/// offered to every enabled target — the clublog offer was missing from
/// handleRecords/handleReplacements, so new QSOs after app start never
/// reached Club Log until a restart or settings change. The engine is
/// driven through the injectable channel callbacks; the TX channels are
/// injected with empty providers so the deterministic outcome of an offer
/// is an auth halt (no Keychain, no network). Settings run against the
/// test-isolated SettingsStore (same redirect pattern as BridgeLog).
@MainActor
final class FanoutEngineTests: XCTestCase {

    private var tempFile: URL!

    override func setUp() {
        super.setUp()
        tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("fanout-engine-test-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempFile)
        super.tearDown()
    }

    private func record(_ call: String) -> AdifRecord {
        AdifRecord(call: call, qsoDate: "20261213", timeOn: "182400",
                   band: "20m", mode: "FT8", rawFields: ["STATION_CALLSIGN": "PT7MS"])
    }

    private func qrzTarget(tx: QrzLogbookTX) -> FanoutEngine.FanoutTarget {
        FanoutEngine.FanoutTarget(id: "qrz", displayName: "QRZ", tx: tx,
                                  isEnabled: { $0.qrzEnabled }, supportsDeletes: true,
                                  credentialsLabel: "API key", retryDelay: 60)
    }

    private func clublogTarget(tx: ClubLogTX) -> FanoutEngine.FanoutTarget {
        FanoutEngine.FanoutTarget(id: "clublog", displayName: "Club Log", tx: tx,
                                  isEnabled: { $0.clublogEnabled }, supportsDeletes: false,
                                  credentialsLabel: "API token", retryDelay: 60)
    }

    /// Both targets enabled, both providers empty: one received QSO must
    /// halt both queues — proof that both channels were offered.
    func testHandleRecordsOffersToAllEnabledTargets() async {
        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: true, clublogEnabled: true))
        let qrzTX = QrzLogbookTX()
        qrzTX.apiKeyProvider = { _ in nil }
        let clublogTX = ClubLogTX()
        clublogTX.tokenProvider = { nil }
        let channel = UdpBroadcastChannel.n1mmFanoutListener()
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempFile),
                                  channel: channel,
                                  targets: [qrzTarget(tx: qrzTX), clublogTarget(tx: clublogTX)])
        let qrzHalt = expectation(description: "qrz auth halt observed")
        let clublogHalt = expectation(description: "clublog auth halt observed")
        engine.onTargetAuthHalt = { targetID, halted in
            guard halted else { return }
            if targetID == "qrz" { qrzHalt.fulfill() }
            if targetID == "clublog" { clublogHalt.fulfill() }
        }
        engine.start()
        // Drive the engine through the real channel callback (the path a
        // UDP broadcast takes into handleRecords).
        channel.onRecords?([record("HB9ABC")], .n1mmContact)
        await fulfillment(of: [qrzHalt, clublogHalt], timeout: 5)
    }

    /// A disabled target is not offered: only the QRZ halt fires, the
    /// clublog record stays pending.
    func testHandleRecordsSkipsDisabledClublog() async {
        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: true, clublogEnabled: false))
        let qrzTX = QrzLogbookTX()
        qrzTX.apiKeyProvider = { _ in nil }
        let clublogTX = ClubLogTX()
        clublogTX.tokenProvider = { nil }
        let store = FanoutStore(fileURL: tempFile)
        let channel = UdpBroadcastChannel.n1mmFanoutListener()
        let engine = FanoutEngine(store: store, channel: channel,
                                  targets: [qrzTarget(tx: qrzTX), clublogTarget(tx: clublogTX)])
        let qrzHalt = expectation(description: "qrz auth halt observed")
        var clublogHaltSeen = false
        engine.onTargetAuthHalt = { targetID, halted in
            guard halted else { return }
            if targetID == "qrz" { qrzHalt.fulfill() }
            if targetID == "clublog" { clublogHaltSeen = true }
        }
        engine.start()
        channel.onRecords?([record("HB9ABC")], .n1mmContact)
        await fulfillment(of: [qrzHalt], timeout: 5)
        XCTAssertFalse(clublogHaltSeen)
        XCTAssertEqual(store.pendingCount(for: "clublog"), 1)
    }

    /// A third target joins via one registry entry — offers reach it
    /// without touching any call site (the structural proof of the target
    /// registry; design doc "Target-Registry statt Hand-Paare").
    func testHandleRecordsOffersToRegistryTargets() async {
        let fake = RecordingTX()
        let target = FanoutEngine.FanoutTarget(id: "fake", displayName: "Fake", tx: fake,
                                               isEnabled: { _ in true }, supportsDeletes: false,
                                               credentialsLabel: "API key", retryDelay: 60)
        let channel = UdpBroadcastChannel.n1mmFanoutListener()
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempFile),
                                  channel: channel, targets: [target])
        engine.start()
        channel.onRecords?([record("HB9ABC")], .n1mmContact)
        // The offer runs synchronously through the registry — no auth
        // halt needed as proof, the channel saw the record directly.
        XCTAssertEqual(fake.sentCalls, ["HB9ABC"])
    }
}

/// Test double: records every offered batch, no network.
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
