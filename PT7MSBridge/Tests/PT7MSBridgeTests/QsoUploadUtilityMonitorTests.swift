import XCTest
@testable import PT7MSBridge

/// The pure matcher of the rival-uploader monitor. NSWorkspace observation
/// itself is system behavior and stays untested — the monitor around it is
/// a thin, logged wrapper.
@MainActor
final class QsoUploadUtilityMonitorTests: XCTestCase {
    func testBundleIDMatch() {
        XCTAssertTrue(QsoUploadUtilityMonitor.isConflict(
            bundleID: "de.dl2rum.QSO-Upload-Utility", appName: nil))
    }

    func testAppNameFallbackMatch() {
        XCTAssertTrue(QsoUploadUtilityMonitor.isConflict(
            bundleID: nil, appName: "QSO Upload Utility"))
        XCTAssertTrue(QsoUploadUtilityMonitor.isConflict(
            bundleID: "com.other.app", appName: "QSO Upload Utility"))
    }

    func testUnrelatedAppDoesNotMatch() {
        XCTAssertFalse(QsoUploadUtilityMonitor.isConflict(
            bundleID: "de.dl2rum.RUMlogNG", appName: "RUMlogNG"))
        XCTAssertFalse(QsoUploadUtilityMonitor.isConflict(
            bundleID: nil, appName: nil))
        XCTAssertFalse(QsoUploadUtilityMonitor.isConflict(
            bundleID: "com.example.QSO-Logger", appName: "QSO Logger"))
    }
}
