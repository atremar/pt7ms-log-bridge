import XCTest
@testable import PT7MSBridge

/// Pure path logic of the login-item toggle. The SMAppService calls
/// themselves are system APIs and stay untested by design — the wrapper
/// is deliberately thin.
final class LoginItemServiceTests: XCTestCase {
    func testApplicationsFolderIsInstallLocation() {
        XCTAssertTrue(LoginItemService.isInstallLocation(
            bundlePath: "/Applications/PT7MSBridge.app", home: "/Users/meno"))
    }

    func testUserApplicationsFolderIsInstallLocation() {
        XCTAssertTrue(LoginItemService.isInstallLocation(
            bundlePath: "/Users/meno/Applications/PT7MSBridge.app", home: "/Users/meno"))
    }

    func testBuildFolderIsNotInstallLocation() {
        XCTAssertFalse(LoginItemService.isInstallLocation(
            bundlePath: "/Users/meno/DATA/REPO/pt7ms-log-bridge/PT7MSBridge/.build/xcodebuild/Build/Products/Debug/PT7MSBridge.app",
            home: "/Users/meno"))
    }

    func testOtherUsersApplicationsFolderIsNotInstallLocation() {
        XCTAssertFalse(LoginItemService.isInstallLocation(
            bundlePath: "/Users/other/Applications/PT7MSBridge.app", home: "/Users/meno"))
    }
}
