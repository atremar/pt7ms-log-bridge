import XCTest
@testable import PT7MSBridge

/// Tests for the UDP In ingest pipeline (role Ingest): echo rule, send flow,
/// error paths and the manual retrigger. The sender and the RUMlogNG check
/// are injected — no AppleScript, no running RUMlogNG.
@MainActor
final class UdpIngestEngineTests: XCTestCase {

    private var tempFile: URL!

    override func setUp() {
        super.setUp()
        tempFile = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("udp-ingest-test-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempFile)
        super.tearDown()
    }

    /// Mutable sender box: tests flip the handler between phases (fail first,
    /// succeed on retry) without rebuilding the engine.
    private final class SenderBox {
        var handler: ([AdifRecord]) async throws -> Void = { _ in }
    }

    private func record(_ call: String) -> AdifRecord {
        AdifRecord(call: call, qsoDate: "20261224", timeOn: "120000",
                   band: "40m", mode: "SSB",
                   rawFields: ["CALL": call, "QSO_DATE": "20261224",
                               "TIME_ON": "120000", "BAND": "40m", "MODE": "SSB"])
    }

    private func makeEngine(sender: @escaping ([AdifRecord]) async throws -> Void,
                            rumlogRunning: Bool = true) -> UdpIngestEngine {
        UdpIngestEngine(store: Store(fileURL: tempFile),
                        sender: sender,
                        isRumlogRunning: { rumlogRunning })
    }

    func testFreshRecordsAreSentAndMarkedImported() async throws {
        let imported = expectation(description: "imported")
        var sent: [AdifRecord] = []
        let engine = makeEngine(sender: { records in
            sent = records
        })
        engine.onCountsChange = { _, importedCount, _, _ in
            if importedCount == 1 { imported.fulfill() }
        }
        engine.start()
        engine.handleRecords([record("HB9ABC")], kind: .rawAdif)
        await fulfillment(of: [imported], timeout: 2)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(engine.store.importedCount, 1)
        XCTAssertEqual(engine.store.pendingCount, 0)
        engine.stop()
    }

    func testDuplicateIsIgnoredWithoutSend() async throws {
        final class Box {
            var handler: ([AdifRecord]) async throws -> Void = { _ in }
            /// The echo's emitCounts re-fires the same counts condition —
            /// the flag gates the expectation off for the echo phase.
            var expectImports = true
        }
        let box = Box()
        let engine = makeEngine(sender: { try await box.handler($0) })
        let imported = expectation(description: "imported")
        engine.onCountsChange = { _, importedCount, _, _ in
            if importedCount == 1 && box.expectImports { imported.fulfill() }
        }
        engine.start()
        engine.handleRecords([record("HB9ABC")], kind: .rawAdif)
        await fulfillment(of: [imported], timeout: 2)

        // The echo: the same QSO again — the store's dedupe must catch it
        // and the sender must never fire. The echo path is fully synchronous
        // (store.add → log), so no wait is needed after handleRecords.
        box.expectImports = false
        box.handler = { _ in XCTFail("echo must not be sent") }
        engine.handleRecords([record("HB9ABC")], kind: .rawAdif)
        XCTAssertEqual(engine.store.importedCount, 1)
        XCTAssertEqual(engine.store.pendingCount, 0)
        engine.stop()
    }

    func testRumlogNotRunningKeepsPending() async throws {
        let stateSeen = expectation(description: "rumlogNotRunning")
        let engine = makeEngine(sender: { _ in
            XCTFail("must not send while RUMlogNG is down")
        }, rumlogRunning: false)
        engine.onStateChange = { state in
            if state == .rumlogNotRunning { stateSeen.fulfill() }
        }
        engine.start()
        engine.handleRecords([record("HB9ABC")], kind: .rawAdif)
        await fulfillment(of: [stateSeen], timeout: 2)
        XCTAssertEqual(engine.store.pendingCount, 1)
        XCTAssertEqual(engine.store.importedCount, 0)
        engine.stop()
    }

    func testMissingPermissionKeepsPending() async throws {
        let stateSeen = expectation(description: "awaitingPermission")
        let engine = makeEngine(sender: { _ in
            throw RumlogScriptError(code: -1743, message: "not authorized")
        }, rumlogRunning: true)
        engine.onStateChange = { state in
            if state == .awaitingPermission { stateSeen.fulfill() }
        }
        engine.start()
        engine.handleRecords([record("HB9ABC")], kind: .rawAdif)
        await fulfillment(of: [stateSeen], timeout: 2)
        // TCC keeps records pending (retry timer / manual retrigger), never failed.
        XCTAssertEqual(engine.store.pendingCount, 1)
        XCTAssertEqual(engine.store.failedCount, 0)
        engine.stop()
    }

    func testGenericErrorMarksFailed() async throws {
        let stateSeen = expectation(description: "error")
        let engine = makeEngine(sender: { _ in
            throw RumlogScriptError(code: -1, message: "script failed")
        }, rumlogRunning: true)
        engine.onStateChange = { state in
            if case .error = state { stateSeen.fulfill() }
        }
        engine.start()
        engine.handleRecords([record("HB9ABC")], kind: .rawAdif)
        await fulfillment(of: [stateSeen], timeout: 2)
        XCTAssertEqual(engine.store.failedCount, 1)
        engine.stop()
    }

    func testRetryAllRequeuesFailedAndSends() async throws {
        final class SenderBox {
            var handler: ([AdifRecord]) async throws -> Void = { _ in }
        }
        let box = SenderBox()
        box.handler = { _ in throw RumlogScriptError(code: -1, message: "down") }
        let engine = makeEngine(sender: { try await box.handler($0) })
        let failed = expectation(description: "failed")
        engine.onCountsChange = { _, _, failedCount, _ in
            if failedCount == 1 { failed.fulfill() }
        }
        engine.start()
        engine.handleRecords([record("HB9ABC")], kind: .rawAdif)
        await fulfillment(of: [failed], timeout: 2)

        // Manual retrigger: the sender now succeeds.
        let imported = expectation(description: "imported")
        box.handler = { _ in }
        engine.onCountsChange = { _, importedCount, _, _ in
            if importedCount == 1 { imported.fulfill() }
        }
        engine.retryAll()
        await fulfillment(of: [imported], timeout: 2)
        XCTAssertEqual(engine.store.importedCount, 1)
        XCTAssertEqual(engine.store.failedCount, 0)
        engine.stop()
    }

    // MARK: - Queue while import in flight

    /// Blocks the first send until opened — simulates an import in flight.
    /// `@unchecked Sendable`: all access is MainActor-confined (the sender
    /// runs on the engine's actor, open() from the test).
    private final class Gate: @unchecked Sendable {
        var continuation: CheckedContinuation<Void, Never>?
        func wait() async {
            await withCheckedContinuation { cont in
                continuation = cont
            }
        }
        func open() {
            continuation?.resume()
            continuation = nil
        }
    }

    func testQueuedWhileImportInFlight() async throws {
        final class SentBox {
            var batches: [[AdifRecord]] = []
            var gateFirst = true
        }
        let gate = Gate()
        let sent = SentBox()
        let sendStarted = expectation(description: "sendStarted")
        let engine = makeEngine(sender: { records in
            sent.batches.append(records)
            if sent.gateFirst {
                sent.gateFirst = false
                sendStarted.fulfill()
                await gate.wait()
            }
        })
        let queued = expectation(description: "queued")
        engine.onCountsChange = { pending, _, _, _ in
            if pending == 2 { queued.fulfill() }
        }
        engine.start()

        // QSO 1: the send starts and blocks in the sender (import in flight).
        engine.handleRecords([record("HB9AAA")], kind: .rawAdif)
        await fulfillment(of: [sendStarted], timeout: 2)
        // QSO 2 arrives while the import is in flight — must be QUEUED in the
        // store, never dropped: the store is the queue.
        engine.handleRecords([record("HB9BBB")], kind: .envelope)
        await fulfillment(of: [queued], timeout: 2)
        XCTAssertEqual(engine.store.pendingCount, 2)
        XCTAssertEqual(sent.batches.count, 1)

        // Release the in-flight send — the auto-drain sends the queued QSO
        // immediately (no 60 s wait for the retry timer).
        gate.open()
        let drained = expectation(description: "drained")
        engine.onCountsChange = { pending, imported, _, _ in
            if pending == 0 && imported == 2 { drained.fulfill() }
        }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertEqual(engine.store.importedCount, 2)
        XCTAssertEqual(sent.batches.count, 2)
        engine.stop()
    }

    // MARK: - Role setting

    func testRoleDefaultsAndLenientDecode() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.adifUdpRole, .observation)
        // An unknown (future) role value must never break settings loading.
        let unknown = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"adifUdpRole": "future-role"}"#.utf8))
        XCTAssertEqual(unknown.adifUdpRole, .observation)
        let ingest = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"adifUdpRole": "ingest"}"#.utf8))
        XCTAssertEqual(ingest.adifUdpRole, .ingest)
    }

    // MARK: - RUMlogNG autostart decision

    func testAutostartDecision() {
        // Opt-in on + RUMlogNG down + not yet launched → launch.
        XCTAssertTrue(StatusModel.shouldAutostart(enabled: true, running: false,
                                                  alreadyLaunched: false))
        // Already launched during this down-period → no second launch.
        XCTAssertFalse(StatusModel.shouldAutostart(enabled: true, running: false,
                                                   alreadyLaunched: true))
        // RUMlogNG up → nothing to do.
        XCTAssertFalse(StatusModel.shouldAutostart(enabled: true, running: true,
                                                   alreadyLaunched: false))
        // Opt-in off → never.
        XCTAssertFalse(StatusModel.shouldAutostart(enabled: false, running: false,
                                                   alreadyLaunched: false))
    }

    func testRumlogAutostartDefaultOff() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(settings.rumlogAutostart)
    }

    // MARK: - Channel gate ("Aus ist Aus", 30.12.2026)

    func testChannelGateBlocksRetryAndResumesWhenActive() async throws {
        var channelActive = false
        let engine = UdpIngestEngine(store: Store(fileURL: tempFile),
                                     sender: { _ in },
                                     isRumlogRunning: { true },
                                     isChannelActive: { channelActive })
        engine.start()
        // Seed a pending record through the store: with the channel off,
        // arrivals would not reach the engine anyway — the automatic retry
        // is what must stay quiet.
        engine.store.add([record("HB9ABC")], sourceFormat: "ADIF")
        XCTAssertEqual(engine.store.pendingCount, 1)
        // Gate closed: the retry tick must not send.
        engine.retryPending()
        XCTAssertEqual(engine.store.pendingCount, 1)
        // Gate open: the next tick sends the pending record.
        channelActive = true
        let imported = expectation(description: "imported after gate opens")
        engine.onCountsChange = { _, importedCount, _, _ in
            if importedCount == 1 { imported.fulfill() }
        }
        engine.retryPending()
        await fulfillment(of: [imported], timeout: 2)
        XCTAssertEqual(engine.store.importedCount, 1)
        XCTAssertEqual(engine.store.pendingCount, 0)
        engine.stop()
    }

    func testManualRetriggerBypassesTheGate() async throws {
        var channelActive = false
        let engine = UdpIngestEngine(store: Store(fileURL: tempFile),
                                     sender: { _ in },
                                     isRumlogRunning: { true },
                                     isChannelActive: { channelActive })
        engine.start()
        engine.store.add([record("HB9ABC")], sourceFormat: "ADIF")
        let imported = expectation(description: "manual retrigger sends")
        engine.onCountsChange = { _, importedCount, _, _ in
            if importedCount == 1 { imported.fulfill() }
        }
        // Explicit user action ("Send pending now") is not gated.
        engine.retryAll()
        await fulfillment(of: [imported], timeout: 2)
        XCTAssertEqual(engine.store.importedCount, 1)
        engine.stop()
    }
}
