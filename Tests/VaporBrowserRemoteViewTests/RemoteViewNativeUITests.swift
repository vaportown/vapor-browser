#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import WebKit
import XCTest
@testable import VaporBrowserRemoteView

/// Interface the page asks for outside its own pixels: dialogs, pickers, menus, permission
/// prompts, and file panels. None may stay open on the host during a view.
// spec: remote-view.page.native-ui (not yet in the public spec)
final class RemoteViewNativeUITests: XCTestCase {
    /// Values set from notification and timer callbacks, which all run on the main thread.
    private final class Box<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    @MainActor
    private func open(installsViewScript: Bool = true) async throws -> (ProbeServers, ProbeTab) {
        let servers = try ProbeServers()
        try await servers.start()
        let tab = ProbeTab(size: CGSize(width: 1280, height: 860), visibility: .hidden, installsViewScript: installsViewScript)
        try await tab.load(servers)
        return (servers, tab)
    }

    /// No test here can reach a real state folder: every probe web view uses a
    /// non-persistent store, and the results file goes to the temporary folder unless a
    /// path is given. `check-remote-view-fence.py` refuses the APIs that resolve real folders.
    @MainActor
    func testProbeTabsReachNoRealStateFolder() throws {
        for visibility in [ProbeVisibility.hidden, .offscreen] {
            let tab = ProbeTab(size: CGSize(width: 200, height: 200), visibility: visibility)
            XCTAssertFalse(tab.webView.configuration.websiteDataStore.isPersistent)
            XCTAssertTrue(tab.webView.configuration.websiteDataStore === ProbeTab.store)
            tab.close()
        }
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? "/var/empty")
        let support = home.appendingPathComponent("Library").appendingPathComponent("Application Support").path
        let results = QualificationRecord.url.standardizedFileURL.path
        if ProcessInfo.processInfo.environment["VAPOR_VIEW_RESULTS"] == nil {
            XCTAssertTrue(results.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path), results)
        }
        XCTAssertFalse(results.hasPrefix(support), results)
        XCTAssertFalse(results.hasPrefix(home.appendingPathComponent(".config").path), results)
    }

    @MainActor
    func testDialogsGoToTheControllingViewerOrKeepTodaysAnswers() async throws {
        let (servers, tab) = try await open()
        let before = HostFocus.now()
        // No controlling viewer: alert is dismissed, confirm is false, prompt has no text.
        for id in ["alert", "confirm", "prompt"] { try await tab.click(id) }
        let settled = await tab.until { tab.nativeUI.notices.filter { if case .dialog = $0 { true } else { false } }.count == 3 }
        XCTAssertTrue(settled)
        let unanswered = try await tab.js("JSON.stringify(probe.results())") as? String ?? ""
        XCTAssertTrue(unanswered.contains(#""confirm":false"#), unanswered)
        XCTAssertTrue(unanswered.contains(#""prompt":null"#), unanswered)
        let origin = "http://127.0.0.1:\(servers.main.port)"
        XCTAssertEqual(tab.nativeUI.notices.compactMap { if case let .dialog(kind, message, from) = $0 { "\(kind) \(message) \(from)" } else { nil } },
                       ["alert probe alert \(origin)", "confirm probe confirm \(origin)", "prompt probe prompt \(origin)"])

        // A controlling viewer answers.
        tab.nativeUI.controllingViewer = { _ in (true, "from the viewer") }
        try await tab.click("confirm")
        try await tab.click("prompt")
        let answered = try await tab.until {
            (try await tab.js("JSON.stringify(probe.results())") as? String ?? "").contains("from the viewer")
        }
        XCTAssertTrue(answered)
        let results = try await tab.js("JSON.stringify(probe.results())") as? String ?? ""
        XCTAssertTrue(results.contains(#""confirm":true"#), results)
        XCTAssertEqual(HostFocus.now(), before)
        tab.close()
        servers.stop()
    }

    @MainActor
    func testFileRequestsGoToTheViewerNamingTheOrigin() async throws {
        let (servers, tab) = try await open()
        let before = HostFocus.now()
        try await tab.click("file")
        let requested = await tab.until { tab.nativeUI.notices.contains(.fileRequested(multiple: false, origin: "http://127.0.0.1:\(servers.main.port)")) }
        XCTAssertTrue(requested)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("view-probe-\(UUID().uuidString).txt")
        try Data("probe".utf8).write(to: file)
        tab.nativeUI.filesFromViewer = { [file] in [file] }
        try await tab.click("file")
        let attached = try await tab.until { try await tab.js("document.getElementById('file').files.length") as? Int == 1 }
        XCTAssertTrue(attached)
        try? FileManager.default.removeItem(at: file)
        XCTAssertEqual(HostFocus.now(), before)
        tab.close()
        servers.stop()
    }

    /// Native clicks on a select, a date input, a colour input, and the context menu target,
    /// and a camera request. If interception failed, a menu, a panel, or a permission prompt
    /// would show on this screen, so this runs only in CI.
    @MainActor
    func testPickersContextMenuAndPermissionsNeverOpenOnTheHost() async throws {
        guard ProbeApplication.allowsHostWideEffects else {
            QualificationRecord.set("native_ui_pickers", ["run": "CI only: a failure would open a menu or panel on this screen"])
            return
        }
        let (servers, tab) = try await open()
        let watchdog = RemoteViewMenuWatchdog()
        var intercepted: [String: Bool] = [:]
        let opened = Box(0)
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in
            opened.value += 1
        }
        for (id, kind) in [("select", "select"), ("date", "date"), ("color", "color")] {
            try await tab.click(id)
            let asked = await tab.until { tab.nativeUI.notices.contains { if case let .picker(_, k, _, _) = $0 { k == kind } else { false } } }
            XCTAssertTrue(asked, "no picker for \(id)")
            intercepted[id] = asked
        }
        let picker = try XCTUnwrap(tab.nativeUI.notices.compactMap { if case let .picker(id, "select", _, options) = $0 { (id, options) } else { nil } }.first)
        XCTAssertEqual(picker.1, ["us", "gb", "jp"])
        // The viewer's answer sets the value; its change event is untrusted, as documented.
        let answered = try await tab.webView.evaluateJavaScript("window.__townVaporView.answerPicker(\(picker.0), 'jp')",
                                                                in: nil, contentWorld: RemoteViewPageScript.world)
        XCTAssertEqual(answered as? Bool, true)
        let value = try await tab.js("document.getElementById('select').value") as? String
        XCTAssertEqual(value, "jp")
        let change = try await tab.log().last { $0["type"] as? String == "change" }
        XCTAssertEqual(change?["trusted"] as? Bool, false)

        // A right click shows no menu.
        try await tab.click("ctx", button: 2)
        let suppressed = await tab.until { tab.nativeUI.notices.contains(.contextMenuSuppressed) }
        XCTAssertTrue(suppressed)

        // A camera request is never granted. In a test process without camera usage strings,
        // WebKit may refuse or hold it before asking the delegate; the run records which.
        try await tab.click("camera")
        _ = try await tab.until(2) { try await tab.js("probe.results().camera") as? String != nil }
        let camera = try await tab.js("probe.results().camera") as? String ?? "unsettled"
        XCTAssertNotEqual(camera, "granted")

        // A page script may write the host's pasteboard after a trusted click, as for a person at the host.
        try await tab.click("clipboard")
        _ = try await tab.until(1) { try await tab.js("probe.results().clipboard") as? String != nil }
        let clipboard = try await tab.js("probe.results().clipboard") as? String ?? "none"

        try? await Task.sleep(nanoseconds: 200_000_000)
        NotificationCenter.default.removeObserver(observer)
        XCTAssertEqual(opened.value, 0, "a native menu opened on the host")
        XCTAssertEqual(watchdog.cancelled, 0)
        watchdog.stop()
        QualificationRecord.set("native_ui_pickers", [
            "menus_opened": opened.value, "pickers_intercepted": intercepted, "context_menu_suppressed": suppressed,
            "camera": camera, "camera_delegate_consulted": tab.nativeUI.notices.contains { if case .permissionDenied = $0 { true } else { false } },
            "clipboard_write_from_trusted_click": clipboard,
        ])
        tab.close()
        servers.stop()
    }

    /// A select the view script did not catch opens a real menu. The watchdog closes it
    /// within its limit, and work on the main thread and off it keeps running meanwhile.
    /// The menu would show on this screen, so this runs only in CI.
    @MainActor
    func testAMenuTheScriptMissedIsClosedByTheWatchdog() async throws {
        guard ProbeApplication.allowsHostWideEffects else {
            QualificationRecord.set("native_ui_watchdog", ["run": "CI only: opens a real menu"])
            return
        }
        let (servers, tab) = try await open(installsViewScript: false)
        let watchdog = RemoteViewMenuWatchdog(limit: 2)
        let began = Box<Date?>(nil), ended = Box<Date?>(nil)
        let start = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in began.value = Date() }
        let end = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in ended.value = Date() }
        // Main-thread timers in common modes keep firing while the menu tracks.
        let ticks = Box(0)
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in ticks.value += 1 }
        RunLoop.main.add(timer, forMode: .common)
        // A request served off the main thread, as the daemon's HTTP server is.
        let served = DispatchSemaphore(value: 0)
        try await tab.click("select")
        let menuOpened = await tab.until(3) { began.value != nil }
        let ticksAtOpen = ticks.value
        DispatchQueue.global().async { served.signal() }
        XCTAssertEqual(served.wait(timeout: .now() + 1), .success)
        let closed = await tab.until(4) { ended.value != nil }
        timer.invalidate()
        NotificationCenter.default.removeObserver(start)
        NotificationCenter.default.removeObserver(end)
        watchdog.stop()
        let open = began.value.flatMap { start in ended.value.map { $0.timeIntervalSince(start) } } ?? -1
        QualificationRecord.set("native_ui_watchdog", ["menu_opened": menuOpened, "closed": closed,
                                                       "open_seconds": (open * 100).rounded() / 100, "main_ticks_while_open": ticks.value - ticksAtOpen])
        if menuOpened {
            XCTAssertTrue(closed)
            XCTAssertLessThan(open, 2.6)
            XCTAssertEqual(watchdog.cancelled, 1)
            XCTAssertGreaterThan(ticks.value - ticksAtOpen, 10)
        }
        tab.close()
        servers.stop()
    }
}
#endif
