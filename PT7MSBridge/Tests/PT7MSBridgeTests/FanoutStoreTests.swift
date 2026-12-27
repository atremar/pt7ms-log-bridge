import XCTest
@testable import PT7MSBridge

final class FanoutStoreTests: XCTestCase {

    private var tempFile: URL!

    override func setUp() {
        super.setUp()
        tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("fanout-test-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempFile)
        super.tearDown()
    }

    private func record(_ call: String) -> AdifRecord {
        AdifRecord(call: call, qsoDate: "20261213", timeOn: "182400", band: "20m", mode: "FT8", rawFields: [:])
    }

    func testAddDedupesAndInitializesTargets() {
        let store = FanoutStore(fileURL: tempFile)
        XCTAssertEqual(store.add([record("HB9ABC")], txTargets: ["qrz"]).count, 1)
        XCTAssertEqual(store.add([record("HB9ABC")], txTargets: ["qrz"]).count, 0)  // dupe
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries[0].uploadState(for: "qrz")?.status, .pending)
        XCTAssertEqual(store.pendingCount(for: "qrz"), 1)
        XCTAssertEqual(store.uploadedCount(for: "qrz"), 0)
    }

    func testPersistenceAcrossInstances() {
        let s1 = FanoutStore(fileURL: tempFile)
        _ = s1.add([record("HB9ABC")], txTargets: ["qrz"])
        s1.flushNow()  // debounced persistence: force the file write
        let s2 = FanoutStore(fileURL: tempFile)  // fresh instance, same file
        XCTAssertEqual(s2.add([record("HB9ABC")], txTargets: ["qrz"]).count, 0)  // survived restart
        XCTAssertEqual(s2.entries.count, 1)
    }

    func testUploadStateTransitions() {
        let store = FanoutStore(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec], txTargets: ["qrz"])

        store.markFailed(rec, tx: "qrz", error: "connection refused")
        XCTAssertEqual(store.pendingCount(for: "qrz"), 0)
        XCTAssertEqual(store.failedCount(for: "qrz"), 1)
        XCTAssertEqual(store.entries[0].uploadState(for: "qrz")?.attempts, 1)
        XCTAssertEqual(store.entries[0].uploadState(for: "qrz")?.lastError, "connection refused")

        store.markPending(rec, tx: "qrz")
        XCTAssertEqual(store.pendingCount(for: "qrz"), 1)
        XCTAssertEqual(store.failedCount(for: "qrz"), 0)

        store.markUploaded(rec, tx: "qrz")
        XCTAssertEqual(store.uploadedCount(for: "qrz"), 1)
        XCTAssertEqual(store.pendingCount(for: "qrz"), 0)
        XCTAssertEqual(store.entries[0].uploadState(for: "qrz")?.lastError, nil)
    }

    func testPerTargetIsolation() {
        let store = FanoutStore(fileURL: tempFile)
        _ = store.add([record("HB9ABC")], txTargets: ["qrz", "clublog"])
        store.markUploaded(record("HB9ABC"), tx: "qrz")
        // qrz uploaded, clublog still pending — states are per QSO+TX.
        XCTAssertEqual(store.uploadedCount(for: "qrz"), 1)
        XCTAssertEqual(store.pendingCount(for: "clublog"), 1)
    }

    /// The receiving channel rides on the entry (the History's Channel
    /// column) — the format alone is ambiguous (the File-In ADIF vs the
    /// UDP-In raw ADIF).
    func testSourceChannelRidesOnEntry() {
        let store = FanoutStore(fileURL: tempFile)
        _ = store.add([record("HB9ABC")], txTargets: ["qrz"],
                      sourceFormat: "N1MM", sourceChannel: "N1MM UDP")
        XCTAssertEqual(store.entries.first?.sourceFormat, "N1MM")
        XCTAssertEqual(store.entries.first?.sourceChannel, "N1MM UDP")
    }

    func testClearAllRemovesEverythingAndForgetsKeys() {
        let store = FanoutStore(fileURL: tempFile)
        let uploaded = record("HB9ABC")
        let pending = record("HB9DEF")
        let failed = record("HB9GHI")
        _ = store.add([uploaded, pending, failed], txTargets: ["qrz"])
        store.markUploaded(uploaded, tx: "qrz")
        store.markFailed(failed, tx: "qrz", error: "HTTP 500")

        let removed = store.clearAll()

        XCTAssertEqual(removed, 3)
        XCTAssertEqual(store.entries.count, 0)
        XCTAssertEqual(store.pendingCount(for: "qrz"), 0)
        XCTAssertEqual(store.uploadedCount(for: "qrz"), 0)
        XCTAssertEqual(store.failedCount(for: "qrz"), 0)
        // All dedupe keys are forgotten: a re-broadcast re-adds the record.
        XCTAssertEqual(store.add([uploaded], txTargets: ["qrz"]).count, 1)
    }

    func testClearAllSurvivesRestart() {
        let store = FanoutStore(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec], txTargets: ["qrz"])
        store.markUploaded(rec, tx: "qrz")
        store.clearAll()

        let reloaded = FanoutStore(fileURL: tempFile)
        XCTAssertEqual(reloaded.entries.count, 0)
        XCTAssertEqual(reloaded.add([rec], txTargets: ["qrz"]).count, 1)
    }

    // MARK: - Edits and deletes

    private func recordWithID(_ call: String, id: String?) -> AdifRecord {
        var fields: [String: String] = [:]
        if let id { fields["APP_PT7MS_N1MMID"] = id }
        return AdifRecord(call: call, qsoDate: "20261213", timeOn: "182400",
                          band: "20m", mode: "FT8", rawFields: fields)
    }

    func testReplaceUpdatesEntryAndRequeues() {
        let store = FanoutStore(fileURL: tempFile)
        let original = recordWithID("HB9ABC", id: "guid-1")
        _ = store.add([original], txTargets: ["qrz"])
        store.markUploaded(original, tx: "qrz")

        var edited = original
        edited.rawFields["NAME"] = "Edited"
        let old = store.applyReplaceIfKnown(edited, txTargets: ["qrz"])

        XCTAssertEqual(old?.call, "HB9ABC")
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries[0].record.rawFields["NAME"], "Edited")
        XCTAssertEqual(store.entries[0].uploadState(for: "qrz")?.status, .pending)
        XCTAssertEqual(store.uploadedCount(for: "qrz"), 0)
        XCTAssertEqual(store.pendingCount(for: "qrz"), 1)
    }

    // MARK: - Target backfill (ensureTargets)

    func testEnsureTargetsBackfillsMissingStatesAsPending() {
        let store = FanoutStore(fileURL: tempFile)
        let uploaded = record("HB9ABC")
        let pending = record("HB9DEF")
        // Pre-clublog store: records carry qrz states only.
        _ = store.add([uploaded, pending], txTargets: ["qrz"])
        store.markUploaded(uploaded, tx: "qrz")

        XCTAssertEqual(store.ensureTargets(["clublog"]), 2)
        // Uploaded and still-pending records both become clublog-pending.
        XCTAssertEqual(store.entries[0].uploadState(for: "clublog")?.status, .pending)
        XCTAssertEqual(store.entries[1].uploadState(for: "clublog")?.status, .pending)
        XCTAssertEqual(store.pendingCount(for: "clublog"), 2)
        // Idempotent: a second pass adds nothing.
        XCTAssertEqual(store.ensureTargets(["clublog"]), 0)
    }

    func testEnsureTargetsKeepsDeletedRecordsDeleted() {
        let store = FanoutStore(fileURL: tempFile)
        let deleted = record("HB9ABC")
        _ = store.add([deleted], txTargets: ["qrz"])
        store.markDeleted(deleted, tx: "qrz")

        XCTAssertEqual(store.ensureTargets(["clublog"]), 1)
        // The source logger removed this QSO: the new target must not
        // resurrect it.
        XCTAssertEqual(store.entries[0].uploadState(for: "clublog")?.status, .deleted)
        XCTAssertEqual(store.pendingCount(for: "clublog"), 0)
    }

    func testEnsureTargetsBackfillSurvivesRestart() {
        let store = FanoutStore(fileURL: tempFile)
        _ = store.add([record("HB9ABC")], txTargets: ["qrz"])
        store.ensureTargets(["clublog"])
        store.flushNow()

        let reloaded = FanoutStore(fileURL: tempFile)
        XCTAssertEqual(reloaded.entries[0].uploadState(for: "clublog")?.status, .pending)
        XCTAssertEqual(reloaded.pendingCount(for: "clublog"), 1)
    }

    /// Option B (26.12.2026): disabling a target prunes its pending/failed
    /// states — final states (uploaded/deleted) and the Compare's skipped
    /// marker survive; enabling backfills the removed ones.
    func testPruneTransientStatesKeepsFinalAndSkipped() {
        let store = FanoutStore(fileURL: tempFile)
        let uploaded = record("HB9ABC")
        let pending = record("HB9DEF")
        let failed = record("HB9GHI")
        let skipped = record("HB9JKL")
        _ = store.add([uploaded, pending, failed, skipped], txTargets: ["clublog"])
        store.markUploaded(uploaded, tx: "clublog")
        store.markFailed(failed, tx: "clublog", error: "HTTP 500")
        store.applyPresenceVerdicts(
            ["clublog": [skipped.dedupeKey: .notVerifiable]],
            records: [skipped], allTargets: ["clublog"])
        XCTAssertEqual(store.pendingCount(for: "clublog"), 1)
        XCTAssertEqual(store.failedCount(for: "clublog"), 1)

        XCTAssertEqual(store.pruneTransientStates(for: "clublog"), 2)

        XCTAssertNil(store.entries[1].uploadState(for: "clublog"))
        XCTAssertNil(store.entries[2].uploadState(for: "clublog"))
        XCTAssertEqual(store.entries[0].uploadState(for: "clublog")?.status, .uploaded)
        XCTAssertEqual(store.entries[3].uploadState(for: "clublog")?.status, .skipped)
        XCTAssertEqual(store.pendingCount(for: "clublog"), 0)
        XCTAssertEqual(store.failedCount(for: "clublog"), 0)
        // Enabling backfills the pruned states; the skipped marker is
        // never recreated (the Compare contract blocks the backfill).
        XCTAssertEqual(store.ensureTargets(["clublog"]), 2)
        XCTAssertEqual(store.entries[1].uploadState(for: "clublog")?.status, .pending)
        XCTAssertEqual(store.entries[3].uploadState(for: "clublog")?.status, .skipped)
    }

    /// The enable-confirmation's count mirrors what ensureTargets would
    /// backfill as pending — deleted entries never count (they backfill
    /// as deleted and never upload).
    func testPendingBackfillCountMirrorsEnsureTargets() {
        let store = FanoutStore(fileURL: tempFile)
        let present = record("HB9ABC")
        let deleted = record("HB9DEF")
        _ = store.add([present, deleted], txTargets: ["qrz"])
        store.markUploaded(present, tx: "qrz")
        store.markDeleted(deleted, tx: "qrz")

        XCTAssertEqual(store.pendingBackfillCount(for: "clublog"), 1)
        // ensureTargets backfills BOTH missing states — the deleted entry
        // comes back as deleted (the Deleted-Guard), only one uploads.
        XCTAssertEqual(store.ensureTargets(["clublog"]), 2)
        XCTAssertEqual(store.entries[0].uploadState(for: "clublog")?.status, .pending)
        XCTAssertEqual(store.entries[1].uploadState(for: "clublog")?.status, .deleted)
        XCTAssertEqual(store.pendingBackfillCount(for: "clublog"), 0)
    }

    /// The "Forget" context action: the entry and its dedupe key are gone
    /// — a corrected re-import re-adds the QSO fresh.
    func testForgetRemovesEntryAndDedupeKey() {
        let store = FanoutStore(fileURL: tempFile)
        let kept = record("HB9ABC")
        let forgotten = record("HB9DEF")
        _ = store.add([kept, forgotten], txTargets: ["qrz"])
        store.markFailed(forgotten, tx: "qrz", error: "HTTP 500")
        XCTAssertEqual(store.entries.count, 2)

        store.forget(dedupeKey: forgotten.dedupeKey)

        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.record.call, "HB9ABC")
        XCTAssertFalse(store.knownKeys.contains(forgotten.dedupeKey))
        XCTAssertEqual(store.failedCount(for: "qrz"), 0)
        let fresh = store.add([forgotten], txTargets: ["qrz"])
        XCTAssertEqual(fresh.count, 1)
    }

    // MARK: - remoteID retention (phase 2)

    func testMarkUploadedRetainsRemoteID() {
        let store = FanoutStore(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec], txTargets: ["clublog"])

        store.markUploaded(rec, tx: "clublog", remoteID: "12345")
        XCTAssertEqual(store.remoteID(of: rec, tx: "clublog"), "12345")

        // A nil (e.g. QRZ-style upload without an ID) never clears a
        // previously retained one.
        store.markUploaded(rec, tx: "clublog")
        XCTAssertEqual(store.remoteID(of: rec, tx: "clublog"), "12345")
        XCTAssertNil(store.remoteID(of: rec, tx: "qrz"))
    }

    func testLegacyFileWithoutRemoteIDLoads() {
        // Pre-phase-2 fanout.json carries no remoteID — nil, not a decode
        // error.
        let legacy = """
        {"knownKeys":[],"entries":[{"record":{"call":"HB9ABC","qsoDate":"20261213","timeOn":"182400","band":"20m","mode":"FT8","rawFields":{}},"receivedAt":700000000.0,"uploads":[{"tx":"clublog","status":"uploaded","attempts":1,"lastError":null,"updatedAt":null}]}]}
        """
        try? legacy.data(using: .utf8)!.write(to: tempFile)
        let store = FanoutStore(fileURL: tempFile)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries[0].uploadState(for: "clublog")?.status, .uploaded)
        XCTAssertNil(store.entries[0].uploadState(for: "clublog")?.remoteID)
    }

    func testReplaceWithoutMatchReturnsNil() {
        let store = FanoutStore(fileURL: tempFile)
        let unknown = recordWithID("HB9XYZ", id: "guid-9")
        XCTAssertNil(store.applyReplaceIfKnown(unknown, txTargets: ["qrz"]))
        // The caller then adds the record as a new QSO.
        XCTAssertEqual(store.add([unknown], txTargets: ["qrz"]).count, 1)
    }

    func testDeletionMatchingByGUIDThenFallback() {
        let store = FanoutStore(fileURL: tempFile)
        _ = store.add([recordWithID("HB9ABC", id: "guid-1"),
                       recordWithID("HB9DEF", id: nil)], txTargets: ["qrz"])
        // GUID match wins.
        XCTAssertEqual(store.entryIndex(matching: ContactDeletion(
            call: "HB9ABC", qsoDate: "20261213", timeOn: "182400", band: nil, n1mmID: "guid-1")), 0)
        // Fallback: call (case-insensitive) + exact date + time — RUMlogNG
        // sends no GUID in <contactdelete> (live evidence 2026-12-15), so
        // real deletes must match without one (revision of the 2026-12-15
        // GUID-only decision).
        XCTAssertEqual(store.entryIndex(matching: ContactDeletion(
            call: "hb9def", qsoDate: "20261213", timeOn: "182400", band: nil, n1mmID: nil)), 1)
        XCTAssertNil(store.entryIndex(matching: ContactDeletion(
            call: "HB9QQQ", qsoDate: "20261213", timeOn: "182400", band: nil, n1mmID: nil)))
        // An unknown GUID falls back to call + time instead of blocking the
        // delete; only an unknown QSO matches nothing.
        XCTAssertEqual(store.entryIndex(matching: ContactDeletion(
            call: "HB9ABC", qsoDate: "20261213", timeOn: "182400", band: nil, n1mmID: "guid-x")), 0)
        XCTAssertNil(store.entryIndex(matching: ContactDeletion(
            call: "HB9QQQ", qsoDate: "20261213", timeOn: "182400", band: nil, n1mmID: "guid-x")))
    }

    func testMarkDeletedAndCounts() {
        let store = FanoutStore(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec], txTargets: ["qrz"])
        store.markDeleted(rec, tx: "qrz")

        XCTAssertEqual(store.entries[0].uploadState(for: "qrz")?.status, .deleted)
        XCTAssertEqual(store.deletedCount(for: "qrz"), 1)
        XCTAssertEqual(store.pendingCount(for: "qrz"), 0)
        // A deleted record is never offered for upload again.
        XCTAssertTrue(store.pendingRecords(for: "qrz").isEmpty)
    }

    func testDeletedStatusSurvivesRestart() {
        let store = FanoutStore(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec], txTargets: ["qrz"])
        store.markDeleted(rec, tx: "qrz")
        store.flushNow()  // debounced persistence: force the file write

        let reloaded = FanoutStore(fileURL: tempFile)
        XCTAssertEqual(reloaded.entries[0].uploadState(for: "qrz")?.status, .deleted)
    }

    // MARK: - File-In delta import seeding

    /// The dry-run verdicts seed the per-target states: present →
    /// uploaded (nothing to send), missing → pending (the delta),
    /// notVerifiable → skipped; a target without a verdict is marked
    /// skipped so the enable backfill can never pick the file's QSOs up.
    func testApplyPresenceVerdictsSeedsStatesPerVerdict() {
        let store = FanoutStore(fileURL: tempFile)
        let present = record("HB9ABC")
        let missing = record("HB9XYZ")
        let unverifiable = record("DL1AA")
        store.add([present, missing, unverifiable], txTargets: [])

        store.applyPresenceVerdicts(
            ["qrz": [present.dedupeKey: .present,
                     missing.dedupeKey: .missing,
                     unverifiable.dedupeKey: .notVerifiable],
             "clublog": [:]],
            records: [present, missing, unverifiable],
            allTargets: ["qrz", "clublog"])

        XCTAssertEqual(store.uploadStatus(of: present, tx: "qrz"), .uploaded)
        XCTAssertEqual(store.uploadStatus(of: missing, tx: "qrz"), .pending)
        XCTAssertEqual(store.uploadStatus(of: unverifiable, tx: "qrz"), .skipped)
        XCTAssertEqual(store.uploadStatus(of: present, tx: "clublog"), .skipped)
        XCTAssertEqual(store.pendingRecords(for: "qrz").map(\.call), ["HB9XYZ"])
        XCTAssertEqual(store.pendingRecords(for: "clublog"), [])
    }

    /// An unchecked target keeps its existing state — a QSO already
    /// uploaded via UDP broadcast stays uploaded; the file-in run does
    /// not overwrite what it did not assess.
    func testApplyPresenceVerdictsKeepsExistingStatesOfUncheckedTargets() {
        let store = FanoutStore(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec], txTargets: ["clublog"])
        store.markUploaded(rec, tx: "clublog")

        store.applyPresenceVerdicts(["qrz": [rec.dedupeKey: .missing]],
                                    records: [rec],
                                    allTargets: ["qrz", "clublog"])

        XCTAssertEqual(store.uploadStatus(of: rec, tx: "clublog"), .uploaded)
        XCTAssertEqual(store.uploadStatus(of: rec, tx: "qrz"), .pending)
    }

    /// No resurrection: a deleted entry keeps its deleted state even
    /// when a stale file claims the QSO is missing.
    func testApplyPresenceVerdictsNeverResurrectsDeletedEntries() {
        let store = FanoutStore(fileURL: tempFile)
        let rec = record("HB9ABC")
        _ = store.add([rec], txTargets: ["qrz"])
        store.markDeleted(rec, tx: "qrz")

        store.applyPresenceVerdicts(["qrz": [rec.dedupeKey: .missing]],
                                    records: [rec],
                                    allTargets: ["qrz", "clublog"])

        XCTAssertEqual(store.uploadStatus(of: rec, tx: "qrz"), .deleted)
        XCTAssertTrue(store.pendingRecords(for: "qrz").isEmpty)
    }
}
