import XCTest
@testable import PT7MSBridge

/// The SettingsStore file watcher (design doc "SettingsStore-File-
/// Watcher"): an external edit of settings.json applies live and posts
/// exactly one `.settingsChanged`; own writes (update) must NOT post a
/// second time — the reload's equality check breaks the loop.
@MainActor
final class SettingsStoreWatcherTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-watcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testExternalEditAppliesAndPostsOnce() async throws {
        let dir = try makeTempDir()
        // The initial file must exist BEFORE the store arms its watcher
        // (fresh-install edge: without a file there is nothing to watch).
        try JSONEncoder().encode(AppSettings.default).write(
            to: dir.appendingPathComponent("settings.json"), options: .atomic)
        let store = SettingsStore(directory: dir)
        XCTAssertFalse(store.settings.qrzEnabled)

        let notified = expectation(forNotification: .settingsChanged, object: nil)
        var external = store.settings
        external = external.with(qrzEnabled: true)
        try JSONEncoder().encode(external).write(
            to: dir.appendingPathComponent("settings.json"), options: .atomic)

        await fulfillment(of: [notified], timeout: 5)
        XCTAssertTrue(store.settings.qrzEnabled, "the external edit applied live")
    }

    func testOwnWriteDoesNotDoublePost() async throws {
        let dir = try makeTempDir()
        try JSONEncoder().encode(AppSettings.default).write(
            to: dir.appendingPathComponent("settings.json"), options: .atomic)
        let store = SettingsStore(directory: dir)

        store.update(store.settings.with(qrzEnabled: true))
        XCTAssertTrue(store.settings.qrzEnabled)

        // update() itself posted once (legitimately). The watcher fires on
        // the atomic write; the reload finds equality and must stay
        // silent — a short inverted wait proves no second post.
        let notified = expectation(forNotification: .settingsChanged, object: nil)
        notified.isInverted = true
        notified.expectationDescription =
            "the watcher must not re-post for the store's own write"
        await fulfillment(of: [notified], timeout: 1)
    }
}