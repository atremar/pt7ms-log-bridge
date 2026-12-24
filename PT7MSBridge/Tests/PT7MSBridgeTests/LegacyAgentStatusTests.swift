import XCTest
@testable import PT7MSBridge

/// Detection and label logic for the retired AutoImport LaunchAgents.
/// The removal itself (launchctl bootout, Trash) touches the live system
/// and stays untested — it is a thin, logged wrapper.
@MainActor
final class LegacyAgentStatusTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legacy-agent-tests-\(UUID().uuidString)", isDirectory: true)
        // Test scaffolding: a failure here fails every test below loudly.
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func touch(_ name: String) throws {
        try Data().write(to: dir.appendingPathComponent(name))
    }

    func testScanEmptyDirectoryFindsNothing() {
        XCTAssertTrue(LegacyAgentStatus.scan(directory: dir).isEmpty)
    }

    func testScanDetectsAllLegacyNamesInFixedOrder() throws {
        try touch("com.AutoImport2.plist")
        try touch("com.AutoImport.plist")
        try touch("com.AutoImport1.plist")
        try touch("com.unrelated.plist")
        let found = LegacyAgentStatus.scan(directory: dir)
        XCTAssertEqual(found.map(\.lastPathComponent),
                       ["com.AutoImport.plist", "com.AutoImport1.plist", "com.AutoImport2.plist"])
    }

    func testScanDetectsSingleAgent() throws {
        try touch("com.AutoImport1.plist")
        XCTAssertEqual(LegacyAgentStatus.scan(directory: dir).map(\.lastPathComponent),
                       ["com.AutoImport1.plist"])
    }

    func testLabelReadsPlistLabelKey() throws {
        let url = dir.appendingPathComponent("com.AutoImport1.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Label": "com.AutoImport1"], format: .xml, options: 0)
        try data.write(to: url)
        XCTAssertEqual(LegacyAgentStatus.label(forPlistAt: url), "com.AutoImport1")
    }

    func testLabelFallsBackToFileNameWhenPlistIsUnreadable() throws {
        let url = dir.appendingPathComponent("com.AutoImport2.plist")
        try Data("not a plist".utf8).write(to: url)
        XCTAssertEqual(LegacyAgentStatus.label(forPlistAt: url), "com.AutoImport2")
    }

    func testLabelFallsBackToFileNameWhenLabelKeyIsMissing() throws {
        let url = dir.appendingPathComponent("com.AutoImport.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["OtherKey": "value"], format: .xml, options: 0)
        try data.write(to: url)
        XCTAssertEqual(LegacyAgentStatus.label(forPlistAt: url), "com.AutoImport")
    }
}
