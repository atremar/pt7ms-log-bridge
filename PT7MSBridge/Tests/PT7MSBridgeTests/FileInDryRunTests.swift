import XCTest
@testable import PT7MSBridge

/// File-In dry run (design doc "Upload-Invariante"): request building,
/// grouping, classification, target selection, and the report assembly.
/// The guarantee under test: the dry run never uploads and never touches
/// the fan-out store.
@MainActor
final class FileInDryRunTests: XCTestCase {

    // MARK: - Request building

    func testFetchDayRequestBodyPinsDayWithoutCallFilter() {
        let body = QrzResponseParser.fetchDayRequestBody(apiKey: "KEY", day: "20240115")
        XCTAssertTrue(body.hasPrefix("KEY=KEY&ACTION=FETCH&OPTION="))
        XCTAssertTrue(body.contains("BETWEEN%3A2024-01-15%2B2024-01-15"))
        XCTAssertFalse(body.contains("CALL%3A"))
        XCTAssertTrue(body.contains("TYPE%3AADIF"))
        XCTAssertTrue(body.contains("AFTERLOGID%3A0"))
    }

    // MARK: - Grouping

    func testGroupByStationDayKeepsFirstSeenOrderAndSplitsStations() {
        let records = [
            record("HB9ABC", station: "PT7MS"),
            record("W1AW", station: "PT7MS"),
            record("HB9ABC", date: "20240114", station: "PT7MS"),
            record("DL1AA", station: "PT7MS/P"),
        ]
        let groups = QrzLogbookTX.groupByStationDay(records)
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups[0].station, "PT7MS")
        XCTAssertEqual(groups[0].day, "20240115")
        XCTAssertEqual(groups[0].records.count, 2)
        XCTAssertEqual(groups[1].day, "20240114")
        XCTAssertEqual(groups[2].station, "PT7MS/P")
    }

    // MARK: - Classification

    func testClassifySeparatesPresentFromMissing() {
        let candidates = [record("HB9ABC", time: "1430")]
        let results = QrzLogbookTX.classify(
            records: [record("HB9ABC", time: "1430"), record("HB9XYZ", time: "1500")],
            candidates: candidates, truncated: false)
        XCTAssertEqual(results[0].presence, .present)
        XCTAssertEqual(results[1].presence, .missing)
    }

    func testClassifyTruncatedViewLeavesEverythingUnverified() {
        let results = QrzLogbookTX.classify(
            records: [record("HB9ABC"), record("HB9XYZ")],
            candidates: [record("HB9ABC")], truncated: true)
        XCTAssertEqual(results.map { $0.presence }, [.notVerifiable, .notVerifiable])
    }

    // MARK: - Settings

    func testLegacySettingsWithoutFileInCompareTargetsDecodeToDefault() {
        // settings.json written before the File-In logbook selection
        // existed.
        let legacy = """
        {"archiveIngest":true,"udpArchiveEnabled":true,"verifyImports":false,
        "fldigiLogPath":"~/.fldigi/temp/log.adif",
        "bridgeLogPath":"~/Documents/PT7MSbridge/bridge.log",
        "archivePath":"~/Documents/PT7MSbridge/archive",
        "clearSourceAfterImport":true,"udpPort":12060,"udpEnabled":true,
        "qrzEnabled":false}
        """
        let settings = try? JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8))
        XCTAssertNotNil(settings)
        XCTAssertEqual(settings?.fileInCompareTargets, ["qrz", "clublog"])
    }

    func testLegacyFileInCompareUploadKeyIsIgnored() {
        // The removed upload-policy key may linger in old settings.json —
        // it must not break decoding.
        let legacy = """
        {"qrzEnabled":false,"fileInCompareUpload":"dryRun"}
        """
        let settings = try? JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(settings?.fileInCompareTargets, ["qrz", "clublog"])
    }

    func testLegacySettingsWithoutHotkeyEnabledDecodeToDefaultOn() {
        // settings.json written before the global hotkey existed — the
        // feature is the point, so the default is ON.
        let legacy = """
        {"qrzEnabled":false}
        """
        let settings = try? JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(settings?.hotkeyEnabled, true)
    }

    func testHotkeyEnabledIsAChangedKey() {
        let changed = AppSettings.default.with(hotkeyEnabled: false)
        XCTAssertTrue(AppSettings.default.changedKeys(vs: changed).contains("hotkeyEnabled"))
    }

    // MARK: - Engine

    func testDryRunAssemblesReportWithoutTouchingTheStore() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let store = FanoutStore(fileURL: tempURL)
        let stub = StubPresenceTX(report: PresenceReport(results: [
            PresenceResult(record: record("HB9ABC"), presence: .present),
            PresenceResult(record: record("HB9XYZ"), presence: .missing),
        ]))
        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: true, clublogEnabled: true,
                                     fileInCompareTargets: ["qrz"]))
        let engine = FanoutEngine(store: store, channel: .n1mmFanoutListener(), targets: [
            FanoutEngine.FanoutTarget(id: "qrz", displayName: "QRZ", tx: stub,
                                      isEnabled: { $0.qrzEnabled }, supportsDeletes: false,
                                      credentialsLabel: "API key", retryDelay: 60),
            FanoutEngine.FanoutTarget(id: "clublog", displayName: "Clublog", tx: ClubLogTX(),
                                      isEnabled: { $0.clublogEnabled }, supportsDeletes: false,
                                      credentialsLabel: "API token", retryDelay: 60),
        ])
        let dryRun = FileInDryRunEngine(fanoutEngine: engine)
        let finished = expectation(description: "dry run report")
        var report: FileInDryRunEngine.Report?
        dryRun.onReport = { report = $0; finished.fulfill() }
        dryRun.run(records: [record("HB9ABC"), record("HB9XYZ")])
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(report?.checkedTargets, ["QRZ"])
        // Clublog is enabled but not selected for the check — it is not
        // part of the run at all (the logbook selection narrows the list).
        XCTAssertEqual(report?.notCheckedTargets, [])
        XCTAssertEqual(report?.targetNames, ["qrz": "QRZ"])
        XCTAssertEqual(report?.entries.count, 2)
        XCTAssertNil(report?.error)
        XCTAssertEqual(report?.missingKeys.count, 1)
        // The guarantee: the dry run never writes the fan-out store.
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testDryRunRetainsLastRunForTheConfirmStep() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let stub = StubPresenceTX(report: PresenceReport(results: [
            PresenceResult(record: record("HB9XYZ"), presence: .missing),
        ]))
        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: true))
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempURL),
                                  channel: .n1mmFanoutListener(), targets: [
            FanoutEngine.FanoutTarget(id: "qrz", displayName: "QRZ", tx: stub,
                                      isEnabled: { $0.qrzEnabled }, supportsDeletes: false,
                                      credentialsLabel: "API key", retryDelay: 60),
        ])
        let dryRun = FileInDryRunEngine(fanoutEngine: engine)
        let finished = expectation(description: "dry run report")
        dryRun.onReport = { _ in finished.fulfill() }
        let records = [record("HB9XYZ")]
        dryRun.run(records: records)
        await fulfillment(of: [finished], timeout: 5)
        // The confirm step's input: records + report travel together.
        XCTAssertEqual(dryRun.lastRun?.records, records)
        XCTAssertEqual(dryRun.lastRun?.report.entries.first?.presence, .missing)
    }

    func testDryRunWithoutCapableTargetReportsError() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: false, clublogEnabled: true,
                                     fileInCompareTargets: []))
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempURL),
                                  channel: .n1mmFanoutListener(), targets: [
            FanoutEngine.FanoutTarget(id: "clublog", displayName: "Clublog", tx: ClubLogTX(),
                                      isEnabled: { $0.clublogEnabled }, supportsDeletes: false,
                                      credentialsLabel: "API token", retryDelay: 60),
        ])
        let dryRun = FileInDryRunEngine(fanoutEngine: engine)
        let finished = expectation(description: "dry run report")
        var report: FileInDryRunEngine.Report?
        dryRun.onReport = { report = $0; finished.fulfill() }
        dryRun.run(records: [record("HB9ABC")])
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(report?.checkedTargets, [])
        XCTAssertEqual(report?.notCheckedTargets, [])
        XCTAssertNotNil(report?.error)
    }

    /// Clublog is now presence-capable: a selected Clublog target is
    /// checked (here with a stub), and the report names it.
    func testDryRunWithSelectedIncapableTargetNamesItNotChecked() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let stub = StubPresenceTX(report: PresenceReport(results: [
            PresenceResult(record: record("HB9ABC"), presence: .present),
        ]))
        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: false, clublogEnabled: true,
                                     fileInCompareTargets: ["clublog"]))
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempURL),
                                  channel: .n1mmFanoutListener(), targets: [
            FanoutEngine.FanoutTarget(id: "clublog", displayName: "Clublog", tx: stub,
                                      isEnabled: { $0.clublogEnabled }, supportsDeletes: false,
                                      credentialsLabel: "API token", retryDelay: 60),
        ])
        let dryRun = FileInDryRunEngine(fanoutEngine: engine)
        let finished = expectation(description: "dry run report")
        var report: FileInDryRunEngine.Report?
        dryRun.onReport = { report = $0; finished.fulfill() }
        dryRun.run(records: [record("HB9ABC")])
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(report?.checkedTargets, ["Clublog"])
        XCTAssertEqual(report?.targetNames, ["clublog": "Clublog"])
        XCTAssertEqual(report?.entries.first?.presence, .present)
        XCTAssertNil(report?.error)
    }

    // MARK: - Check queue (watchfolder rapid drops)

    /// A gated stub: the first `gatesRemaining` checkPresence calls suspend
    /// until `release()` — that keeps a run in flight while the test fires
    /// more run() calls at the engine.
    private final class GatedPresenceTX: PresenceCheckingTX {
        let id = "stub"
        var onEvent: ((TXUploadEvent) -> Void)?
        var shouldUpload: ((AdifRecord) -> Bool)?
        var remoteIDProvider: ((AdifRecord) -> String?)?
        /// Fires when checkPresence actually suspends on the gate — the
        /// test must wait for this before releasing (the run's Task may
        /// not have started otherwise).
        var onEnter: (() -> Void)?
        private let report: PresenceReport
        private var gatesRemaining: Int
        private var continuation: CheckedContinuation<PresenceReport, Never>?

        init(report: PresenceReport, gates: Int) {
            self.report = report
            self.gatesRemaining = gates
        }

        func send(_ records: [AdifRecord]) throws {}

        func reset() {}

        func checkPresence(_ records: [AdifRecord],
                           progress: @escaping (Int, Int) -> Void) async -> PresenceReport {
            if gatesRemaining > 0 {
                gatesRemaining -= 1
                return await withCheckedContinuation { continuation in
                    self.continuation = continuation
                    self.onEnter?()
                }
            }
            return report
        }

        func release() {
            continuation?.resume(returning: report)
            continuation = nil
        }
    }

    func testRunWhileRunningQueuesAndExecutesSequentially() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let stub = GatedPresenceTX(report: PresenceReport(results: []), gates: 1)
        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: true,
                                     fileInCompareTargets: ["qrz"]))
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempURL),
                                  channel: .n1mmFanoutListener(), targets: [
            FanoutEngine.FanoutTarget(id: "qrz", displayName: "QRZ", tx: stub,
                                      isEnabled: { $0.qrzEnabled }, supportsDeletes: false,
                                      credentialsLabel: "API key", retryDelay: 60),
        ])
        let dryRun = FileInDryRunEngine(fanoutEngine: engine)
        var reports: [FileInDryRunEngine.Report] = []
        var runCalls: [String] = []
        let bothDone = expectation(description: "both checks finished")
        dryRun.onReport = { report in
            reports.append(report)
            runCalls.append(dryRun.lastRun?.records.first?.call ?? "?")
            if reports.count == 2 { bothDone.fulfill() }
        }

        let entered = expectation(description: "first check in flight")
        stub.onEnter = { entered.fulfill() }
        dryRun.run(records: [record("HB9ABC")])   // in flight (gated)
        dryRun.run(records: [record("HB9XYZ")])   // queued
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertEqual(reports.count, 0, "nothing finishes while the gate holds")

        stub.release()                             // first run completes, queue drains
        await fulfillment(of: [bothDone], timeout: 5)
        guard reports.count == 2 else {
            return XCTFail("expected 2 reports, got \(reports.count)")
        }
        XCTAssertEqual(runCalls, ["HB9ABC", "HB9XYZ"],
                       "the queued check must run in arrival order, not be dropped")
    }

    func testQueueCapDropsOldestQueuedCheck() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let stub = GatedPresenceTX(report: PresenceReport(results: []), gates: 1)
        SettingsStore.shared.update(
            AppSettings.default.with(udpEnabled: false, qrzEnabled: true,
                                     fileInCompareTargets: ["qrz"]))
        let engine = FanoutEngine(store: FanoutStore(fileURL: tempURL),
                                  channel: .n1mmFanoutListener(), targets: [
            FanoutEngine.FanoutTarget(id: "qrz", displayName: "QRZ", tx: stub,
                                      isEnabled: { $0.qrzEnabled }, supportsDeletes: false,
                                      credentialsLabel: "API key", retryDelay: 60),
        ])
        let dryRun = FileInDryRunEngine(fanoutEngine: engine)
        var calls: [String] = []
        let allDone = expectation(description: "all surviving checks finished")
        dryRun.onReport = { report in
            calls.append(dryRun.lastRun?.records.first?.call ?? "?")
            if calls.count == 11 { allDone.fulfill() }
        }

        let entered = expectation(description: "first check in flight")
        stub.onEnter = { entered.fulfill() }
        dryRun.run(records: [record("A")])         // in flight (gated)
        await fulfillment(of: [entered], timeout: 5)
        // 11 more while in flight: the queue caps at 10 — "B" (the oldest
        // queued) is dropped, "C"…"L" survive.
        for call in ["B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L"] {
            dryRun.run(records: [record(call)])
        }
        stub.release()
        await fulfillment(of: [allDone], timeout: 5)

        guard calls.count == 11 else {
            return XCTFail("expected 11 reports, got \(calls.count): \(calls)")
        }
        XCTAssertEqual(calls.first, "A")
        XCTAssertFalse(calls.contains("B"), "the oldest queued check was dropped at the cap")
        XCTAssertEqual(calls.dropFirst(), ["C", "D", "E", "F", "G", "H", "I", "J", "K", "L"],
                       "arrival order preserved after the drop")
    }

    // MARK: - Helpers

    private func record(_ call: String, date: String = "20240115",
                        time: String = "1430", station: String = "PT7MS") -> AdifRecord {
        AdifRecord(call: call, qsoDate: date, timeOn: time, band: "20m", mode: "SSB",
                   rawFields: ["STATION_CALLSIGN": station])
    }
}

/// Presence-check stub: returns the canned report, no network.
private final class StubPresenceTX: PresenceCheckingTX {
    let id = "stub"
    var onEvent: ((TXUploadEvent) -> Void)?
    var shouldUpload: ((AdifRecord) -> Bool)?
    var remoteIDProvider: ((AdifRecord) -> String?)?
    let report: PresenceReport

    init(report: PresenceReport) {
        self.report = report
    }

    func send(_ records: [AdifRecord]) throws {}

    func reset() {}

    func checkPresence(_ records: [AdifRecord],
                       progress: @escaping (Int, Int) -> Void) async -> PresenceReport {
        progress(records.count, records.count)
        return report
    }
}
