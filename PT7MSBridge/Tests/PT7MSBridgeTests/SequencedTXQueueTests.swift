import XCTest
@testable import PT7MSBridge

/// SequencedTXQueue tests (design doc "Gemeinsame Cloud-TX-Bausteine"):
/// dedupe, enqueue/drain-time gates, halt semantics, cancel, reset and
/// re-enqueue from within a performer. Pacing is 0 so drains run fast.
@MainActor
final class SequencedTXQueueTests: XCTestCase {

    private func record(_ call: String) -> AdifRecord {
        AdifRecord(call: call, qsoDate: "20261213", timeOn: "182400",
                   band: "20m", mode: "FT8", rawFields: ["STATION_CALLSIGN": "PT7MS"])
    }

    private func uploadedEvent(_ record: AdifRecord) -> TXUploadEvent {
        .uploaded(record: record, detail: nil, remoteID: nil)
    }

    func testEnqueueDedupesByRecordKey() async {
        let queue = SequencedTXQueue(pacing: 0)
        var performed: [String] = []
        let done = expectation(description: "record performed once")
        queue.onEvent = { event in
            if case .uploaded(let record, _, _) = event {
                performed.append(record.call)
                done.fulfill()
            }
        }
        let rec = record("HB9ABC")
        queue.enqueue(records: [rec, rec], gate: nil) { rec in
            .performed(self.uploadedEvent(rec))
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(performed, ["HB9ABC"])
    }

    func testGateFiltersAtEnqueueTime() async {
        let queue = SequencedTXQueue(pacing: 0)
        var performed = false
        queue.onEvent = { _ in performed = true }
        queue.enqueue(records: [record("HB9ABC")], gate: { _ in false }) { rec in
            .performed(self.uploadedEvent(rec))
        }
        // Give a would-be drain the chance to prove it never fires.
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(performed)
    }

    func testGateRechecksAtDrainTime() async {
        let queue = SequencedTXQueue(pacing: 0)
        var performed = false
        queue.onEvent = { _ in performed = true }
        var gateCalls = 0
        // True at enqueue time (record is queued), false at drain time
        // (store state changed) — the record must be skipped, not
        // performed.
        let gate: (AdifRecord) -> Bool = { _ in
            gateCalls += 1
            return gateCalls == 1
        }
        queue.enqueue(records: [record("HB9ABC")], gate: gate) { rec in
            .performed(self.uploadedEvent(rec))
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(gateCalls, 2)
        XCTAssertFalse(performed)
    }

    func testHaltClearsQueueAndStopsDrain() async {
        let queue = SequencedTXQueue(pacing: 0)
        var performed: [String] = []
        var haltMessage: String?
        let halt = expectation(description: "halt reported")
        queue.onEvent = { event in
            switch event {
            case .authHalt(let message):
                haltMessage = message
                halt.fulfill()
            case .uploaded(let record, _, _):
                performed.append(record.call)
            default:
                break
            }
        }
        queue.enqueue(records: [record("HB9ABC"), record("HB9DEF")], gate: nil) { rec in
            if rec.call == "HB9ABC" {
                return .halted("No credentials for \(rec.call)")
            }
            return .performed(self.uploadedEvent(rec))
        }
        await fulfillment(of: [halt], timeout: 5)
        // The queued second record was dropped, not performed.
        XCTAssertEqual(performed, [])
        XCTAssertEqual(haltMessage, "No credentials for HB9ABC")
    }

    func testCancelOperationsRemovesQueuedWork() async {
        let queue = SequencedTXQueue(pacing: 0)
        var performed: [String] = []
        let done = expectation(description: "surviving record performed")
        queue.onEvent = { event in
            if case .uploaded(let record, _, _) = event {
                performed.append(record.call)
                done.fulfill()
            }
        }
        let survivor = record("HB9ABC")
        let cancelled = record("HB9DEF")
        // No await between enqueue and cancel: the drain task has not
        // started yet, so the cancel deterministically wins the race.
        queue.enqueue(records: [survivor, cancelled], gate: nil) { rec in
            .performed(self.uploadedEvent(rec))
        }
        XCTAssertEqual(queue.cancelOperations(matching: [cancelled.dedupeKey]), 1)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(performed, ["HB9ABC"])
    }

    func testResetDropsQueuedWork() async {
        let queue = SequencedTXQueue(pacing: 0)
        var performed = false
        queue.onEvent = { _ in performed = true }
        queue.enqueue(records: [record("HB9ABC")], gate: nil) { rec in
            .performed(self.uploadedEvent(rec))
        }
        queue.reset()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(performed)
    }

    func testReEnqueueFromWithinPerformerIsNotLost() async {
        let queue = SequencedTXQueue(pacing: 0)
        var performed: [String] = []
        let done = expectation(description: "both records performed")
        queue.onEvent = { event in
            if case .uploaded(let record, _, _) = event {
                performed.append(record.call)
                if performed.count == 2 { done.fulfill() }
            }
        }
        let first = record("HB9ABC")
        let second = record("HB9DEF")
        queue.enqueue(records: [first], gate: nil) { rec in
            // Enqueue the next record from inside the performer — the
            // drain must pick it up (same or next drain pass).
            queue.enqueue(records: [second], gate: nil) { rec in
                .performed(self.uploadedEvent(rec))
            }
            return .performed(self.uploadedEvent(rec))
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(performed.sorted(), ["HB9ABC", "HB9DEF"])
    }
}
