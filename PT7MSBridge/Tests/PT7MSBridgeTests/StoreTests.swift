import XCTest
@testable import PT7MSBridge

final class StoreTests: XCTestCase {

    private var tempFile: URL!

    override func setUp() {
        super.setUp()
        tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("store-test-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempFile)
        super.tearDown()
    }

    private func record(_ call: String) -> AdifRecord {
        AdifRecord(call: call, qsoDate: "20261212", timeOn: "143500", band: "20m", mode: "FT8", rawFields: [:])
    }

    func testAddReturnsOnlyFreshRecords() {
        let store = Store(fileURL: tempFile)
        XCTAssertEqual(store.add([record("HB9ABC")]).count, 1)
        XCTAssertEqual(store.add([record("HB9ABC")]).count, 0)  // dupe
        XCTAssertEqual(store.add([record("LU1AAA")]).count, 1)
    }

    func testPersistenceAcrossInstances() {
        let s1 = Store(fileURL: tempFile)
        _ = s1.add([record("HB9ABC")])
        s1.flushNow()  // debounced persistence: force the file write
        let s2 = Store(fileURL: tempFile)  // fresh instance, same file
        XCTAssertEqual(s2.add([record("HB9ABC")]).count, 0)  // survived restart
    }

    func testMarkImportedAndPending() {
        let store = Store(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec])
        XCTAssertEqual(store.pending.count, 1)
        store.markImported([rec])
        XCTAssertEqual(store.pending.count, 0)
        XCTAssertEqual(store.imported.count, 1)
    }

    func testFailedAndRequeue() {
        let store = Store(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec])
        store.markFailed([rec])
        XCTAssertEqual(store.pending.count, 0)
        XCTAssertEqual(store.failed.count, 1)
        store.markPending([rec])
        XCTAssertEqual(store.pending.count, 1)
        XCTAssertEqual(store.failed.count, 0)
        XCTAssertEqual(store.imported.count, 0)
    }

    func testMarkPendingOnlyAffectsFailedEntries() {
        let store = Store(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec])
        store.markImported([rec])
        store.markPending([rec])  // must not resurrect imported entries
        XCTAssertEqual(store.imported.count, 1)
        XCTAssertEqual(store.pending.count, 0)
    }

    func testClearHistoryRemovesOnlyImportedAndKeepsDedupe() {
        let store = Store(fileURL: tempFile)
        _ = store.add([record("HB9ABC")])
        store.markImported([record("HB9ABC")])
        _ = store.add([record("LU1AAA")])
        store.markFailed([record("LU1AAA")])
        _ = store.add([record("PY2ABC")])  // stays pending

        store.clearHistory()

        XCTAssertEqual(store.imported.count, 0)
        XCTAssertEqual(store.failed.count, 1)
        XCTAssertEqual(store.pending.count, 1)
        // Dedupe memory survives the clear: fldigi's log.adif still contains
        // the QSO, so re-reading it must not offer it again.
        XCTAssertEqual(store.add([record("HB9ABC")]).count, 0)
    }

    func testLegacyStoreFileFormatLoads() throws {
        let entry = ImportEntry(record: record("HB9ABC"), importedAt: nil, status: .imported)
        try JSONEncoder().encode([entry]).write(to: tempFile)
        let store = Store(fileURL: tempFile)  // pre-StoreFile array format
        XCTAssertEqual(store.imported.count, 1)
        XCTAssertEqual(store.add([record("HB9ABC")]).count, 0)  // dedupe from legacy file
    }

    @MainActor
    func testLegacySettingsWithoutUdpArchivePathDecodeToDefault() throws {
        // settings.json written before udpArchivePath existed (no key at all).
        let legacy = """
        {"archiveIngest":true,"udpArchiveEnabled":true,"verifyImports":false,
        "fldigiLogPath":"~/.fldigi/temp/log.adif",
        "bridgeLogPath":"~/Documents/PT7MSbridge/bridge.log",
        "archivePath":"~/Documents/PT7MSbridge/archive",
        "clearSourceAfterImport":true,"udpPort":12060,"udpEnabled":true,
        "qrzEnabled":false}
        """
        let settings = try JSONDecoder().decode(AppSettings.self,
                                                from: Data(legacy.utf8))
        XCTAssertEqual(settings.udpArchivePath, AppSettings.default.udpArchivePath)
        XCTAssertEqual(settings.udpArchiveDirURL.path,
                       AppSettings.default.udpArchiveDirURL.path)
    }

    @MainActor
    func testLegacySettingsWithoutLogTimestampUTCDecodeToDefault() throws {
        // settings.json written before logTimestampUTC existed (no key at all).
        let legacy = """
        {"archiveIngest":true,"udpArchiveEnabled":true,"verifyImports":false,
        "fldigiLogPath":"~/.fldigi/temp/log.adif",
        "bridgeLogPath":"~/Documents/PT7MSbridge/bridge.log",
        "archivePath":"~/Documents/PT7MSbridge/archive",
        "clearSourceAfterImport":true,"udpPort":12060,"udpEnabled":true,
        "qrzEnabled":false}
        """
        let settings = try JSONDecoder().decode(AppSettings.self,
                                                from: Data(legacy.utf8))
        XCTAssertEqual(settings.logTimestampUTC, AppSettings.default.logTimestampUTC)
    }

    @MainActor
    func testLegacySettingsWithoutFldigiEnabledDecodeToDefault() throws {
        // settings.json written before fldigiEnabled existed (no key at all).
        let legacy = """
        {"archiveIngest":true,"udpArchiveEnabled":true,"verifyImports":false,
        "fldigiLogPath":"~/.fldigi/temp/log.adif",
        "bridgeLogPath":"~/Documents/PT7MSbridge/bridge.log",
        "archivePath":"~/Documents/PT7MSbridge/archive",
        "clearSourceAfterImport":true,"udpPort":12060,"udpEnabled":true,
        "qrzEnabled":false}
        """
        let settings = try JSONDecoder().decode(AppSettings.self,
                                                from: Data(legacy.utf8))
        XCTAssertTrue(settings.fldigiEnabled)
    }

    func testDedupeSurvivesHistoryClearAcrossRestart() {
        let s1 = Store(fileURL: tempFile)
        _ = s1.add([record("HB9ABC")])
        s1.markImported([record("HB9ABC")])
        s1.clearHistory()

        let s2 = Store(fileURL: tempFile)  // fresh instance, same file
        XCTAssertEqual(s2.add([record("HB9ABC")]).count, 0)  // knownKeys persisted
        XCTAssertEqual(s2.entries.count, 0)  // history is gone
    }

    func testClearAllRemovesEverythingAndForgetsKeys() {
        let store = Store(fileURL: tempFile)
        _ = store.add([record("HB9ABC")])
        store.markImported([record("HB9ABC")])
        _ = store.add([record("HB9DEF")])  // stays pending
        _ = store.add([record("HB9GHI")])
        store.markFailed([record("HB9GHI")])

        let removed = store.clearAll()

        XCTAssertEqual(removed, 3)
        XCTAssertEqual(store.entries.count, 0)
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(store.importedCount, 0)
        XCTAssertEqual(store.failedCount, 0)
        // The dedupe memory is gone: the same record counts as new again.
        XCTAssertEqual(store.add([record("HB9ABC")]).count, 1)
    }

    func testClearAllSurvivesRestart() {
        let s1 = Store(fileURL: tempFile)
        _ = s1.add([record("HB9ABC")])
        s1.markImported([record("HB9ABC")])
        s1.clearAll()

        let s2 = Store(fileURL: tempFile)  // fresh instance, same file
        XCTAssertEqual(s2.entries.count, 0)
        XCTAssertEqual(s2.pendingCount, 0)
        // The dedupe memory is gone: the same record counts as new again.
        XCTAssertEqual(s2.add([record("HB9ABC")]).count, 1)
    }

    // MARK: - History / archive separation

    func testArchiveBatchWritesWhenEnabled() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("store-arch-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // C-11: archiving is opt-in and off by default, so the "when enabled"
        // case must opt in explicitly instead of relying on the settings default.
        let store = Store(fileURL: tempFile,
                          settings: AppSettings.default.with(archiveIngest: true),
                          baseDirectory: base)

        let archived = try XCTUnwrap(store.archiveBatch([record("HB9ABC")], ok: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archived.path))
        XCTAssertTrue(archived.path.contains("/archive/"))
    }

    func testArchiveBatchDisabledBySettingButHistoryKept() {
        let store = Store(fileURL: tempFile,
                          settings: AppSettings.default.with(archiveIngest: false))

        XCTAssertNil(store.archiveBatch([record("HB9ABC")], ok: true))
        // History is always kept, independent of the archive toggle.
        XCTAssertEqual(store.add([record("HB9ABC")]).count, 1)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.pending.count, 1)
    }
}
