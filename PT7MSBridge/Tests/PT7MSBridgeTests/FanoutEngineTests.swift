import XCTest
@testable import PT7MSBridge

/// Engine trigger tests (review fix 23.12.2026): a received QSO must be
/// offered to every enabled target — the clublog offer was missing from
/// handleRecords/handleReplacements, so new QSOs after app start never
/// reached Clublog until a restart or settings change. The engine is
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
        FanoutEngine.FanoutTarget(id: "clublog", displayName: "Clublog", tx: tx,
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

    /// A disabled target is not offered and not tracked (Option B): only
    /// the QRZ halt fires; the clublog queue stays empty — enabling
    /// backfills the record (testEnablingClublogBackfillsEarlierQSOs).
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
        // Option B: the disabled target tracks nothing.
        XCTAssertEqual(store.pendingCount(for: "clublog"), 0)
        XCTAssertNil(store.entries[0].uploadState(for: "clublog"))
    }

    /// Option B (26.12.2026): a target enabled AFTER QSOs arrived
    /// backfills them (ensureTargets) — the queue fills at enable time,
    /// not while the target is off.
    func testEnablingClublogBackfillsEarlierQSOs() async {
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
        engine.start()
        channel.onRecords?([record("HB9ABC")], .n1mmContact)
        // Clublog is off: nothing tracked for it.
        XCTAssertEqual(store.pendingCount(for: "clublog"), 0)
        XCTAssertNil(store.entries[0].uploadState(for: "clublog"))

        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: true, clublogEnabled: true))
        engine.applySettings()

        // The enable backfills the earlier QSO into the clublog queue.
        XCTAssertEqual(store.pendingCount(for: "clublog"), 1)
        XCTAssertEqual(store.entries[0].uploadState(for: "clublog")?.status, .pending)
        engine.stop()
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

    // MARK: - File-In delta import

    /// The confirmed delta import sends exactly the missing QSOs —
    /// present ones are seeded uploaded and never offered.
    func testImportFileInDeltaSendsOnlyMissingQSOs() {
        let fake = RecordingTX()
        let target = FanoutEngine.FanoutTarget(id: "fake", displayName: "Fake", tx: fake,
                                               isEnabled: { _ in true }, supportsDeletes: false,
                                               credentialsLabel: "API key", retryDelay: 60)
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempFile),
                                  channel: UdpBroadcastChannel.n1mmFanoutListener(),
                                  targets: [target])
        engine.start()
        let present = record("HB9ABC")
        let missing = record("HB9XYZ")
        let report = FileInDryRunEngine.Report(
            checkedTargets: ["Fake"], notCheckedTargets: [],
            targetNames: ["fake": "Fake"],
            entries: [
                FileInDryRunEngine.Entry(record: present, targetID: "fake", presence: .present),
                FileInDryRunEngine.Entry(record: missing, targetID: "fake", presence: .missing),
            ], error: nil)

        engine.importFileInDelta(records: [present, missing], report: report,
                                 sourceFormat: "ADIF")

        XCTAssertEqual(fake.sentCalls, ["HB9XYZ"], "only the missing QSO is sent")
    }

    /// A target that was not part of the check receives nothing — its
    /// states are seeded skipped, so no later backfill can pick the
    /// file's QSOs up either.
    func testImportFileInDeltaSkipsUncheckedTargets() {
        let checked = RecordingTX()
        let unchecked = RecordingTX()
        let store = FanoutStore(fileURL: tempFile)
        let engine = FanoutEngine(
            store: store,
            channel: UdpBroadcastChannel.n1mmFanoutListener(),
            targets: [
                FanoutEngine.FanoutTarget(id: "checked", displayName: "Checked", tx: checked,
                                          isEnabled: { _ in true }, supportsDeletes: false,
                                          credentialsLabel: "API key", retryDelay: 60),
                FanoutEngine.FanoutTarget(id: "unchecked", displayName: "Unchecked", tx: unchecked,
                                          isEnabled: { _ in true }, supportsDeletes: false,
                                          credentialsLabel: "API key", retryDelay: 60),
            ])
        engine.start()
        let rec = record("HB9ABC")
        let report = FileInDryRunEngine.Report(
            checkedTargets: ["Checked"], notCheckedTargets: [],
            targetNames: ["checked": "Checked"],
            entries: [FileInDryRunEngine.Entry(record: rec, targetID: "checked", presence: .missing)],
            error: nil)

        engine.importFileInDelta(records: [rec], report: report, sourceFormat: "ADIF")

        XCTAssertEqual(checked.sentCalls, ["HB9ABC"])
        XCTAssertEqual(unchecked.sentCalls, [], "the unchecked target receives nothing")
        XCTAssertEqual(store.uploadStatus(of: rec, tx: "unchecked"), .skipped)
    }

    /// No resurrection: a QSO deleted in the source logger is not
    /// re-uploaded by the delta import even when the file still has it.
    func testImportFileInDeltaNeverResurrectsDeletedEntries() {
        let fake = RecordingTX()
        let store = FanoutStore(fileURL: tempFile)
        let engine = FanoutEngine(
            store: store,
            channel: UdpBroadcastChannel.n1mmFanoutListener(),
            targets: [FanoutEngine.FanoutTarget(id: "fake", displayName: "Fake", tx: fake,
                                               isEnabled: { _ in true }, supportsDeletes: false,
                                               credentialsLabel: "API key", retryDelay: 60)])
        engine.start()
        let rec = record("HB9ABC")
        _ = store.add([rec], txTargets: ["fake"])
        store.markDeleted(rec, tx: "fake")
        let report = FileInDryRunEngine.Report(
            checkedTargets: ["Fake"], notCheckedTargets: [],
            targetNames: ["fake": "Fake"],
            entries: [FileInDryRunEngine.Entry(record: rec, targetID: "fake", presence: .missing)],
            error: nil)

        engine.importFileInDelta(records: [rec], report: report, sourceFormat: "ADIF")

        XCTAssertEqual(store.uploadStatus(of: rec, tx: "fake"), .deleted)
        XCTAssertEqual(fake.sentCalls, [], "a deleted QSO is never re-uploaded")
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
