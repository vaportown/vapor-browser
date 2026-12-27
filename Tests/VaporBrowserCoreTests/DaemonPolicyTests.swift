// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import XCTest

final class DaemonPolicyTests: XCTestCase {
    // MARK: - Page-initiated navigation

    func testPagesMayOnlyNavigateToHTTPAndHTTPS() {
        let allowed = ["http://example.com/", "https://example.com/a?b=c", "HTTPS://EXAMPLE.COM", "about:blank"]
        for raw in allowed {
            XCTAssertTrue(WebNavigationPolicy.allowsPageInitiatedNavigation(to: URL(string: raw)), raw)
        }
        let refused = [
            "file:///etc/hosts",
            "FILE:///private/tmp/secret.txt",
            "data:text/html,<script>alert(1)</script>",
            "javascript:document.title=1",
            "blob:https://example.com/0f3c",
            "about:srcdoc",
            "ftp://example.com/",
            "x-apple-helpviewer://open",
        ]
        for raw in refused {
            XCTAssertFalse(WebNavigationPolicy.allowsPageInitiatedNavigation(to: URL(string: raw)), raw)
        }
        XCTAssertFalse(WebNavigationPolicy.allowsPageInitiatedNavigation(to: nil))
    }

    func testPopupsOnlyLoadHTTPAndHTTPS() {
        XCTAssertTrue(WebNavigationPolicy.allowsPopup(to: URL(string: "https://example.com/next")))
        XCTAssertTrue(WebNavigationPolicy.allowsPopup(to: URL(string: "http://127.0.0.1:8080/")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: URL(string: "file:///private/tmp/secret.txt")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: URL(string: "data:text/plain,hi")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: URL(string: "javascript:void 0")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: URL(string: "about:blank")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: nil))
    }

    // MARK: - Bundle placement (Sparkle)

    // spec[verify update.apps.own-channel]
    func testPackageManagerKeepsControlOfBrowserUpdates() {
        for path in ["/opt/homebrew/Caskroom/vapor-browser/1/VaporBrowser.app",
                     "/opt/homebrew/Cellar/vapor-browser/1/VaporBrowser.app",
                     "/nix/store/1/Applications/VaporBrowser.app"] {
            XCTAssertFalse(BundlePlacement.allowsSelfUpdate(bundlePath: path, hasBundleIdentifier: true), path)
        }
    }

    func testEmbeddedCopiesNeverSelfUpdate() {
        let embedded = [
            "/Applications/Vapor.app/Contents/Helpers/VaporBrowser.app",
            "/Users/someone/Applications/Vapor.app/Contents/Helpers/VaporBrowser.app/",
            "/Applications/Vapor.app/Contents/Library/LoginItems/VaporBrowser.app",
            "/Applications/Vapor.app/Contents/VaporBrowser.app",
        ]
        for path in embedded {
            XCTAssertTrue(BundlePlacement.isEmbeddedInAnotherApp(bundlePath: path), path)
            XCTAssertFalse(BundlePlacement.allowsSelfUpdate(bundlePath: path, hasBundleIdentifier: true), path)
        }
    }

    func testStandaloneInstallSelfUpdates() {
        for path in ["/Applications/VaporBrowser.app", "/Users/someone/Applications/VaporBrowser.app"] {
            XCTAssertFalse(BundlePlacement.isEmbeddedInAnotherApp(bundlePath: path), path)
            XCTAssertTrue(BundlePlacement.allowsSelfUpdate(bundlePath: path, hasBundleIdentifier: true), path)
        }
        // A bare binary or a bundle without an identifier has no updater.
        XCTAssertFalse(BundlePlacement.allowsSelfUpdate(bundlePath: "/usr/local/bin", hasBundleIdentifier: false))
        XCTAssertFalse(BundlePlacement.allowsSelfUpdate(bundlePath: "/Applications/VaporBrowser.app", hasBundleIdentifier: false))
        // A folder merely named like an app's Contents is not a bundle.
        XCTAssertFalse(BundlePlacement.isEmbeddedInAnotherApp(bundlePath: "/Users/someone/Contents/VaporBrowser.app"))
    }

    // MARK: - Launched with no arguments

    func testLaunchServicesStartKickstartsTheInstalledService() {
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: [], runningFromAppBundle: true, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: true),
            .kickstartService
        )
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: ["-psn_0_12345"], runningFromAppBundle: true, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: true),
            .kickstartService
        )
    }

    func testLaunchServicesStartOpensDesktopWithoutAnInstalledService() {
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: [], runningFromAppBundle: true, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: false),
            .openDesktop
        )
    }

    func testTerminalOrUnbundledLaunchPrintsHelp() {
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: [], runningFromAppBundle: true, stdinIsTerminal: true, stdoutIsTerminal: true, launchAgentInstalled: true),
            .printHelp
        )
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: [], runningFromAppBundle: false, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: true),
            .printHelp
        )
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: ["serve"], runningFromAppBundle: true, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: true),
            .printHelp
        )
    }

    func testOpeningTheDesktopDoesNotWaitForServiceRecovery() {
        let addressReady = DispatchSemaphore(value: 0)
        let restored = DispatchSemaphore(value: 0)
        NoArgumentLaunch.launchInstalled(updateRelaunch: false, versionAfterUpdate: {
            XCTFail("An ordinary launch waited for the installed version")
            return "old"
        }, restoreService: { version in
            XCTAssertEqual(NoArgumentLaunch.kickstartArguments(
                serviceTarget: "test", runningVersion: version, thisVersion: "new"
            ), ["kickstart", "test"])
            guard addressReady.wait(timeout: .now() + 2) == .success else {
                XCTFail("Service recovery blocked the desktop")
                return
            }
            restored.signal()
        }, showDesktop: {
            addressReady.signal()
        })
        XCTAssertEqual(restored.wait(timeout: .now() + 2), .success)
    }

    func testUpdateRelaunchFinishesRestorationWithoutOpeningAWindow() {
        let restored = DispatchSemaphore(value: 0)
        NoArgumentLaunch.launchInstalled(updateRelaunch: true, versionAfterUpdate: { "old" }, restoreService: { version in
            XCTAssertEqual(NoArgumentLaunch.kickstartArguments(
                serviceTarget: "test", runningVersion: version, thisVersion: "new"
            ), ["kickstart", "-k", "test"])
            restored.signal()
        }, showDesktop: {
            XCTFail("An update opened the desktop")
        })
        XCTAssertEqual(restored.wait(timeout: .now()), .success)
    }

    func testRelaunchRestartsAServiceRunningAnotherVersion() {
        let target = "gui/501/town.vapor.browser"
        XCTAssertEqual(
            NoArgumentLaunch.kickstartArguments(serviceTarget: target, runningVersion: "0.4.3", thisVersion: "0.4.4"),
            ["kickstart", "-k", target]
        )
        XCTAssertEqual(
            NoArgumentLaunch.kickstartArguments(serviceTarget: target, runningVersion: "0.4.4", thisVersion: "0.4.4"),
            ["kickstart", target]
        )
        XCTAssertEqual(
            NoArgumentLaunch.kickstartArguments(serviceTarget: target, runningVersion: nil, thisVersion: "0.4.4"),
            ["kickstart", target]
        )
        // A copy that is not the service's binary never restarts the running service.
        XCTAssertEqual(
            NoArgumentLaunch.kickstartArguments(serviceTarget: target, runningVersion: "0.4.5", thisVersion: "0.4.4", isServiceBinary: false),
            ["kickstart", target]
        )
    }

    // MARK: - Update install gate

    func testUpdatesWaitUntilNobodyIsUsingTheDaemon() {
        let quiet: UInt64 = 300_000
        let now: UInt64 = 1_000_000
        XCTAssertTrue(UpdateInstallGate.canInstallNow(tabs: [], nowMs: now, quietMs: quiet))
        XCTAssertTrue(UpdateInstallGate.canInstallNow(
            tabs: [TabActivitySnapshot(tabId: "t", lastActiveAtMs: now - quiet)], nowMs: now, quietMs: quiet
        ))
        let blockers = [
            TabActivitySnapshot(tabId: "recent", lastActiveAtMs: now - 1_000),
            TabActivitySnapshot(tabId: "visible", lastActiveAtMs: 0, isVisible: true),
            TabActivitySnapshot(tabId: "minimized", lastActiveAtMs: 0, isMiniaturized: true),
            TabActivitySnapshot(tabId: "handoff", lastActiveAtMs: 0, hasActiveHandoff: true),
            TabActivitySnapshot(tabId: "busy", lastActiveAtMs: 0, isBusy: true),
            TabActivitySnapshot(tabId: "future", lastActiveAtMs: now + 1),
        ]
        for blocker in blockers {
            XCTAssertFalse(UpdateInstallGate.canInstallNow(
                tabs: [TabActivitySnapshot(tabId: "idle", lastActiveAtMs: 0), blocker], nowMs: now, quietMs: quiet
            ), blocker.tabId)
        }
    }

    func testTabInfoCarriesAnOptionalWarning() throws {
        let plain = try JSONEncoder().encode(BrowserTabInfo(tabId: "t", profile: "p", url: "u", title: "", epoch: 1))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("warning"))
        let warned = BrowserTabInfo(tabId: "t", profile: "p", url: "u", title: "", epoch: 1, warning: "slow")
        let decoded = try JSONDecoder().decode(BrowserTabInfo.self, from: JSONEncoder().encode(warned))
        XCTAssertEqual(decoded, warned)
        // Older daemons send no warning.
        let legacy = try JSONDecoder().decode(BrowserTabInfo.self, from: Data(#"{"tabId":"t","profile":"p","url":"u","title":"","epoch":1}"#.utf8))
        XCTAssertNil(legacy.warning)
    }

    func testAgentTargetMatchesWebKitRewrites() {
        func same(_ a: String, _ b: String) -> Bool {
            WebNavigationPolicy.isSameNavigationTarget(requested: URL(string: a)!, seen: URL(string: b)!)
        }
        XCTAssertTrue(same("file:/tmp/a%20b.html", "file:///tmp/a%20b.html"))
        XCTAssertTrue(same("file://localhost/tmp/x.html", "file:///tmp/x.html"))
        XCTAssertTrue(same("FILE:///tmp/x.html", "file:///tmp/x.html"))
        XCTAssertTrue(same("HTTPS://Example.COM/a%2fb", "https://example.com/a%2Fb"))
        XCTAssertTrue(same("data:text/html,%3ctitle%3eX", "data:text/html,%3Ctitle%3EX"))
        // Different targets stay different: path case, other files, other schemes.
        XCTAssertFalse(same("file:///tmp/x.html", "file:///tmp/X.html"))
        XCTAssertFalse(same("file:///tmp/x.html", "file:///etc/hosts"))
        XCTAssertFalse(same("https://example.com/", "data:text/html,hi"))
        XCTAssertFalse(same("data:text/html,a", "data:text/html,b"))
    }

    // MARK: - Navigation load tracking

    private final class NavToken {}
    private struct TestLoadError: Error, Equatable { let reason: String }

    func testInitialAboutBlankDoesNotResolveOrCommitTrackedLoad() {
        let requested = NavToken()
        let stray = NavToken()
        let blankURL = URL(string: "about:blank")
        var tracker = NavigationLoadTracker()
        tracker.begin(expectsNonBlankTarget: true)
        XCTAssertNil(tracker.bind(navigationID: ObjectIdentifier(requested), missingNavigationError: TestLoadError(reason: "missing")))

        // Implicit initial about:blank callbacks carry nil or an unrelated navigation token.
        XCTAssertFalse(tracker.didStartProvisionalNavigation(navigationID: ObjectIdentifier(stray)))
        XCTAssertFalse(tracker.didCommit(navigationID: nil, currentURL: blankURL))
        XCTAssertEqual(
            tracker.didFinish(navigationID: nil, currentURL: blankURL, blankFallbackError: TestLoadError(reason: "blank")),
            .ignored
        )
        XCTAssertFalse(tracker.didCommit(navigationID: ObjectIdentifier(stray), currentURL: blankURL))
        XCTAssertEqual(
            tracker.didFinish(navigationID: ObjectIdentifier(stray), currentURL: blankURL, blankFallbackError: TestLoadError(reason: "blank")),
            .ignored
        )
        XCTAssertFalse(tracker.didCommitSinceLoadBegan)
        XCTAssertTrue(tracker.isLoading)

        // When the requested navigation then fails (e.g. connection refused), the load fails cleanly.
        XCTAssertTrue(tracker.didFail(
            navigationID: ObjectIdentifier(requested),
            isCancelled: false,
            error: TestLoadError(reason: "refused")
        ))
        XCTAssertFalse(tracker.isLoading)
        if case .settled(.failure(let err)) = tracker.phase {
            XCTAssertEqual(err as? TestLoadError, TestLoadError(reason: "refused"))
        } else {
            XCTFail("Expected settled failure, got \(tracker.phase)")
        }
    }

    func testTrackedLoadFinishingOnAboutBlankWithoutTargetFailsClosed() {
        let requested = NavToken()
        let blankURL = URL(string: "about:blank")
        var tracker = NavigationLoadTracker()
        tracker.begin(expectsNonBlankTarget: true)
        tracker.bind(navigationID: ObjectIdentifier(requested), missingNavigationError: nil)

        // If WebKit substitutes about:blank on the tracked navigation instead of loading http://127.0.0.1:1/,
        // neither commit nor finish treats the blank frame as the requested page.
        XCTAssertFalse(tracker.didCommit(navigationID: ObjectIdentifier(requested), currentURL: blankURL))
        XCTAssertFalse(tracker.didCommitSinceLoadBegan)
        XCTAssertEqual(
            tracker.didFinish(
                navigationID: ObjectIdentifier(requested),
                currentURL: blankURL,
                blankFallbackError: TestLoadError(reason: "blank-fallback")
            ),
            .failedBlankFallback
        )
        if case .settled(.failure(let err)) = tracker.phase {
            XCTAssertEqual(err as? TestLoadError, TestLoadError(reason: "blank-fallback"))
        } else {
            XCTFail("Expected blank fallback failure, got \(tracker.phase)")
        }
    }

    func testAllowBlankNavigationRequiresPriorCommitAndPreCommitCancelFailsFast() {
        let requested = NavToken()
        let blankRedirect = NavToken()
        let blankURL = URL(string: "about:blank")
        let pageURL = URL(string: "https://example.com/app")

        // 1. Pre-commit allowBlankNavigation() must not disarm expectsNonBlankTarget.
        var preCommit = NavigationLoadTracker()
        preCommit.begin(expectsNonBlankTarget: true)
        preCommit.bind(navigationID: ObjectIdentifier(requested), missingNavigationError: nil)
        preCommit.allowBlankNavigation()
        XCTAssertEqual(
            preCommit.didFinish(
                navigationID: ObjectIdentifier(requested),
                currentURL: blankURL,
                blankFallbackError: TestLoadError(reason: "still-guarded")
            ),
            .failedBlankFallback
        )

        // 2. Post-commit allowBlankNavigation() allows a committed page to navigate to about:blank.
        var postCommit = NavigationLoadTracker()
        postCommit.begin(expectsNonBlankTarget: true)
        postCommit.bind(navigationID: ObjectIdentifier(requested), missingNavigationError: nil)
        XCTAssertTrue(postCommit.didCommit(navigationID: ObjectIdentifier(requested), currentURL: pageURL))
        postCommit.allowBlankNavigation()
        XCTAssertTrue(postCommit.didStartProvisionalNavigation(navigationID: ObjectIdentifier(blankRedirect)))
        XCTAssertTrue(postCommit.didCommit(navigationID: ObjectIdentifier(blankRedirect), currentURL: blankURL))
        XCTAssertEqual(
            postCommit.didFinish(
                navigationID: ObjectIdentifier(blankRedirect),
                currentURL: blankURL,
                blankFallbackError: TestLoadError(reason: "unexpected")
            ),
            .succeeded
        )

        // 3. Pre-commit cancellation of the bound navigation fails immediately instead of stalling.
        let other = NavToken()
        var cancelled = NavigationLoadTracker()
        cancelled.begin(expectsNonBlankTarget: true)
        // Prior-load cancellation before bind is ignored.
        XCTAssertFalse(cancelled.didFail(
            navigationID: ObjectIdentifier(other),
            isCancelled: true,
            error: TestLoadError(reason: "prior-cancel")
        ))
        cancelled.bind(navigationID: ObjectIdentifier(requested), missingNavigationError: nil)
        XCTAssertTrue(cancelled.didFail(
            navigationID: ObjectIdentifier(requested),
            isCancelled: true,
            error: TestLoadError(reason: "provisional-cancel")
        ))
        if case .settled(.failure(let err)) = cancelled.phase {
            XCTAssertEqual(err as? TestLoadError, TestLoadError(reason: "provisional-cancel"))
        } else {
            XCTFail("Expected immediate failure on pre-commit cancel, got \(cancelled.phase)")
        }
    }

    func testSynchronousFailureBeforeBindAndWaitIsRetained() {
        let requested = NavToken()
        var tracker = NavigationLoadTracker()
        tracker.begin(expectsNonBlankTarget: true)

        // WebKit can reject a restricted port synchronously inside `load(_:)` before `bind` or `waitForLoad`.
        XCTAssertTrue(tracker.didFail(
            navigationID: ObjectIdentifier(requested),
            isCancelled: false,
            error: TestLoadError(reason: "restricted-port")
        ))
        XCTAssertNil(tracker.bind(
            navigationID: ObjectIdentifier(requested),
            missingNavigationError: TestLoadError(reason: "missing")
        ))
        if case .settled(.failure(let err)) = tracker.phase {
            XCTAssertEqual(err as? TestLoadError, TestLoadError(reason: "restricted-port"))
        } else {
            XCTFail("Expected pre-wait failure to remain settled, got \(tracker.phase)")
        }
    }

    func testClientRedirectAfterCommitAdoptsFollowUpNavigation() {
        let initial = NavToken()
        let redirected = NavToken()
        let startURL = URL(string: "https://example.com/start")
        let finalURL = URL(string: "https://example.com/final")
        var tracker = NavigationLoadTracker()
        tracker.begin(expectsNonBlankTarget: true)
        tracker.bind(navigationID: ObjectIdentifier(initial), missingNavigationError: nil)

        XCTAssertTrue(tracker.didCommit(navigationID: ObjectIdentifier(initial), currentURL: startURL))
        XCTAssertTrue(tracker.didCommitSinceLoadBegan)

        // Inline script navigates to a second URL before the first document's onload finishes.
        XCTAssertTrue(tracker.didStartProvisionalNavigation(navigationID: ObjectIdentifier(redirected)))
        XCTAssertFalse(tracker.didFail(
            navigationID: ObjectIdentifier(initial),
            isCancelled: true,
            error: TestLoadError(reason: "cancelled")
        ))
        XCTAssertTrue(tracker.didCommit(navigationID: ObjectIdentifier(redirected), currentURL: finalURL))
        XCTAssertEqual(
            tracker.didFinish(
                navigationID: ObjectIdentifier(redirected),
                currentURL: finalURL,
                blankFallbackError: TestLoadError(reason: "blank")
            ),
            .succeeded
        )
        if case .settled(.success) = tracker.phase {} else {
            XCTFail("Expected settled success after client redirect, got \(tracker.phase)")
        }
    }
}
