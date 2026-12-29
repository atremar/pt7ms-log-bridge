import XCTest
@testable import PT7MSBridge

/// The File-In watchfolder (design doc "File-In-Watchfolder"): discovery
/// filters, the stability guard (a half-copied file must not parse as
/// fragments), and the processed/ move with collision handling. The
/// DispatchSource wiring itself is thin — the behavioral tests drive
/// `scan()` directly with a temp inbox.
@MainActor
final class FileInWatchfolderTests: XCTestCase {

    // MARK: - Discovery

    func testDiscoveryFiltersNonAdifAndDotfiles() {
        let contents = [
            URL(fileURLWithPath: "/inbox/log.adif"),
            URL(fileURLWithPath: "/inbox/EXPORT.ADIF"),
            URL(fileURLWithPath: "/inbox/.hidden.adif"),
            URL(fileURLWithPath: "/inbox/notes.txt"),
            URL(fileURLWithPath: "/inbox/no-extension"),
        ]
        let names = FileInWatchfolder.adifFiles(in: contents).map(\.lastPathComponent)
        XCTAssertEqual(names, ["log.adif", "EXPORT.ADIF"])
    }

    // MARK: - Stability guard + processed/ move

    func testScanProcessesOnlyStableFilesAndMovesToProcessed() throws {
        let inbox = try makeTempInbox()
        let folder = FileInWatchfolder(inboxURL: inbox)
        var processed: [URL] = []
        folder.onFile = { processed.append($0) }
        folder.arm()
        defer { folder.disarm() }

        let file = inbox.appendingPathComponent("test.adif")
        try "data".write(to: file, atomically: true, encoding: .utf8)

        folder.scan()  // first sighting — recorded, not yet ready
        XCTAssertTrue(processed.isEmpty, "a file seen once must not process (half-copy guard)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        folder.scan()  // same size again — stable, process + move
        XCTAssertEqual(processed.map(\.lastPathComponent), ["test.adif"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let processedContents = (try? FileManager.default.contentsOfDirectory(
            at: inbox.appendingPathComponent("processed"),
            includingPropertiesForKeys: nil)) ?? []
        XCTAssertEqual(processedContents.count, 1)
        XCTAssertTrue(processedContents[0].lastPathComponent.hasSuffix("test.adif"),
                      "the processed name carries the timestamp prefix")
    }

    func testScanIgnoresProcessedSubfolderAndNonAdif() throws {
        let inbox = try makeTempInbox()
        let folder = FileInWatchfolder(inboxURL: inbox)
        var processed: [URL] = []
        folder.onFile = { processed.append($0) }
        folder.arm()
        defer { folder.disarm() }

        try "x".write(to: inbox.appendingPathComponent("notes.txt"),
                      atomically: true, encoding: .utf8)
        try "x".write(to: inbox.appendingPathComponent("processed/old.adif"),
                      atomically: true, encoding: .utf8)

        folder.scan()
        folder.scan()

        XCTAssertTrue(processed.isEmpty, "only inbox-level .adif files are candidates")
    }

    func testDisarmStopsProcessing() throws {
        let inbox = try makeTempInbox()
        let folder = FileInWatchfolder(inboxURL: inbox)
        var processed: [URL] = []
        folder.onFile = { processed.append($0) }
        folder.arm()
        folder.disarm()

        try "data".write(to: inbox.appendingPathComponent("test.adif"),
                         atomically: true, encoding: .utf8)
        folder.scan()
        folder.scan()

        XCTAssertTrue(processed.isEmpty, "a disarmed watchfolder never processes")
    }

    // MARK: - processed/ naming

    func testProcessedTargetNameResolvesCollisions() {
        let url = URL(fileURLWithPath: "/inbox/log.adif")
        let existing = [
            URL(fileURLWithPath: "/inbox/processed/20261229-044500-log.adif"),
            URL(fileURLWithPath: "/inbox/processed/20261229-044500-1-log.adif"),
        ]
        XCTAssertEqual(
            FileInWatchfolder.processedTargetName(for: url, existing: existing,
                                                  stamp: "20261229-044500"),
            "20261229-044500-2-log.adif")
        XCTAssertEqual(
            FileInWatchfolder.processedTargetName(for: url, existing: [],
                                                  stamp: "20261229-044500"),
            "20261229-044500-log.adif")
    }

    // MARK: - Helpers

    private func makeTempInbox() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("watchfolder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}