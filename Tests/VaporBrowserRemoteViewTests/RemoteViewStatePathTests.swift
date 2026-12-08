#if VAPOR_REMOTE_VIEW_LAB
import WebKit
import XCTest
@testable import VaporBrowserRemoteView

/// No probe test can reach a real state folder: every probe web view's configuration uses
/// one non-persistent store, and the results file goes to the temporary folder unless a path
/// is given. `check-remote-view-fence.py` refuses the APIs that resolve real folders. This
/// opens no web view, so it runs everywhere.
final class RemoteViewStatePathTests: XCTestCase {
    @MainActor
    func testProbeTabsReachNoRealStateFolder() throws {
        let configuration = ProbeTab.configuration()
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(configuration.websiteDataStore === ProbeTab.store)
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? "/var/empty")
        let support = home.appendingPathComponent("Library").appendingPathComponent("Application Support").path
        let results = QualificationRecord.url.standardizedFileURL.path
        if ProcessInfo.processInfo.environment["VAPOR_VIEW_RESULTS"] == nil {
            XCTAssertTrue(results.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path), results)
        }
        XCTAssertFalse(results.hasPrefix(support), results)
        XCTAssertFalse(results.hasPrefix(home.appendingPathComponent(".config").path), results)
    }

    /// Outside this repository's CI the web-view cases skip, whatever `CI` says.
    func testWebViewCasesNeedTheWorkflowsOwnSwitch() {
        let environment = ProcessInfo.processInfo.environment
        let expected = environment["VAPOR_VIEW_HOST_TESTS"] == "1" && environment["GITHUB_ACTIONS"] == "true"
        XCTAssertEqual(ProbeHost.enabled, expected)
    }
}
#endif
