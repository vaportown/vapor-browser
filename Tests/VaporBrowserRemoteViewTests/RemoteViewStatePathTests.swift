// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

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

    /// Outside GitHub's hosted runners the web-view cases skip, whatever `CI` says; each of
    /// the three variables is needed.
    func testWebViewCasesNeedTheWorkflowsSwitchOnAHostedRunner() {
        let full = ["VAPOR_VIEW_HOST_TESTS": "1", "GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "github-hosted"]
        XCTAssertTrue(ProbeHost.enabled(in: full))
        for key in full.keys {
            var missing = full
            missing[key] = nil
            XCTAssertFalse(ProbeHost.enabled(in: missing), key)
        }
        XCTAssertFalse(ProbeHost.enabled(in: full.merging(["RUNNER_ENVIRONMENT": "self-hosted"]) { $1 }))
        XCTAssertFalse(ProbeHost.enabled(in: ["CI": "true", "VAPOR_VIEW_HOST_TESTS": "1"]))
        XCTAssertEqual(ProbeHost.enabled, ProbeHost.enabled(in: ProcessInfo.processInfo.environment))
    }
}
#endif
