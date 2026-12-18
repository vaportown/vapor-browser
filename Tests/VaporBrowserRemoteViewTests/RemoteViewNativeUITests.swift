// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import WebKit
import XCTest
import os
@testable import VaporBrowserRemoteView

/// Interface the page asks for outside its own pixels: dialogs, pickers, menus, permission
/// prompts, and file panels. None may stay open on the host during a view.
// spec: remote-view.page.native-ui (not yet in the public spec)
final class RemoteViewNativeUITests: ProbeTestCase {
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

    @MainActor
    func testDialogsGoToTheControllingViewerOrKeepTodaysAnswers() async throws {
        let (servers, tab) = try await open()
        defer { tab.close(); servers.stop() }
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
    }

    @MainActor
    func testFileRequestsGoToTheViewerNamingTheOrigin() async throws {
        let (servers, tab) = try await open()
        defer { tab.close(); servers.stop() }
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
    }

    /// Native clicks on a select, a date input, a colour input, and the context menu target,
    /// and a camera request. If interception failed, a menu, a panel, or a permission prompt
    /// would show on the screen.
    @MainActor
    func testPickersContextMenuAndPermissionsNeverOpenOnTheHost() async throws {
        let (servers, tab) = try await open()
        defer { tab.close(); servers.stop() }
        let windowsBefore = NSApp.windows.filter(\.isVisible).count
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
        // A colour input opens the shared colour panel and a date input a popover window.
        XCTAssertFalse(NSColorPanel.sharedColorPanelExists, "the colour panel opened")
        XCTAssertEqual(NSApp.windows.filter(\.isVisible).count, windowsBefore, "a picker window opened")
        XCTAssertEqual(watchdog.cancelled, 0)
        watchdog.stop()
        QualificationRecord.set("native_ui_pickers", [
            "menus_opened": opened.value, "pickers_intercepted": intercepted, "context_menu_suppressed": suppressed,
            "camera": camera, "camera_delegate_consulted": tab.nativeUI.notices.contains { if case .permissionDenied = $0 { true } else { false } },
            "clipboard_write_from_trusted_click": clipboard,
        ])
    }

    /// A select the view script did not catch opens a real menu. The watchdog closes it
    /// within its limit, and work on the main thread and off it keeps running meanwhile.
    @MainActor
    func testAMenuTheScriptMissedIsClosedByTheWatchdog() async throws {
        let (servers, tab) = try await open(installsViewScript: false)
        defer { tab.close(); servers.stop() }
        // A hidden XCTest process can be throttled while the menu is tracking.
        // Request timely timer delivery just for this responsiveness probe.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Measure menu tracking responsiveness")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let watchdog = RemoteViewMenuWatchdog(limit: 2)
        let began = Box<Date?>(nil), ended = Box<Date?>(nil)
        // Wait for the matching close notification without polling the same main thread
        // whose responsiveness the timer measures. Retain a close during the request.
        let (closures, signal) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        // Record only real main-thread timer callbacks during the first tracked menu.
        // A different menu opening or closing never changes the measurement.
        let ticks = Box<[TimeInterval]>([])
        let menu = Box<ObjectIdentifier?>(nil)
        let start = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard menu.value == nil, let object = note.object as? NSMenu else { return }
            menu.value = ObjectIdentifier(object)
            began.value = Date()
            ticks.value = []
        }
        let end = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
            guard let object = note.object as? NSMenu, menu.value == ObjectIdentifier(object), ended.value == nil else { return }
            ended.value = Date()
            signal.yield(true)
            signal.finish()
        }
        // A hidden test process can have a repeating Foundation timer
        // coalesced during event tracking. Request a wake-up every 50 ms.
        // Only count blocks that the actual main run loop executes while
        // tracking. A stalled main thread cannot accumulate a catch-up burst.
        let pending = OSAllocatedUnfairLock(initialState: false)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInteractive))
        timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50), leeway: .nanoseconds(0))
        timer.setEventHandler { @Sendable in
            guard pending.withLock({ busy in
                guard !busy else { return false }
                busy = true
                return true
            }) else { return }
            let sent = Date()
            CFRunLoopPerformBlock(CFRunLoopGetMain(), RunLoop.Mode.common.rawValue as CFString) {
                defer { pending.withLock { $0 = false } }
                guard let start = began.value, sent >= start, ended.value == nil else { return }
                XCTAssertTrue(Thread.isMainThread)
                ticks.value.append(Date().timeIntervalSince(start))
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        timer.resume()
        defer {
            timer.cancel()
            NotificationCenter.default.removeObserver(start)
            NotificationCenter.default.removeObserver(end)
            watchdog.stop()
        }
        // A request served off the main thread, as the daemon's HTTP server is. The test waits
        // for it off the main thread too, so the wait itself never stops the timer.
        let served = DispatchSemaphore(value: 0)
        try await tab.click("select")
        let menuOpened = await tab.until(3) { began.value != nil }
        DispatchQueue.global().async { served.signal() }
        let servedInTime = await withCheckedContinuation { (waiter: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global().async { waiter.resume(returning: served.wait(timeout: .now() + 1) == .success) }
        }
        let openWhenServed = ended.value == nil
        XCTAssertTrue(servedInTime, "a request off the main thread was not served within 1 s")
        XCTAssertTrue(openWhenServed, "the menu closed before the request off the main thread was served")
        let deadline = Task.detached {
            try await Task.sleep(for: .seconds(4))
            signal.finish()
        }
        var events = closures.makeAsyncIterator()
        let closed = await events.next() == true
        deadline.cancel()
        let open = began.value.flatMap { start in ended.value.map { $0.timeIntervalSince(start) } } ?? -1
        let samples = ticks.value
        let gaps = zip([0] + samples, samples + [open]).map { $1 - $0 }
        QualificationRecord.set("native_ui_watchdog", [
            "menu_opened": menuOpened, "closed": closed, "open_seconds": (open * 100).rounded() / 100,
            "main_ticks_while_open": samples.count, "first_tick_ms": ((samples.first ?? -1) * 1_000).rounded(),
            "longest_gap_ms": ((gaps.max() ?? -1) * 1_000).rounded(),
        ])
        XCTAssertTrue(menuOpened, "the select opened no menu, so the watchdog was not exercised")
        XCTAssertTrue(closed)
        XCTAssertLessThan(open, 2.6)
        XCTAssertEqual(watchdog.cancelled, 1)
        XCTAssertGreaterThan(samples.count, 10, "seconds after opening: \(samples)")
    }
}
#endif
