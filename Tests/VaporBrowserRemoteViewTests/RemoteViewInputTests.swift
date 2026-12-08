#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import Carbon
import XCTest
@testable import VaporBrowserRemoteView

/// The input table on the probe page, in a tab window that is never ordered in.
final class RemoteViewInputTests: XCTestCase {
    @MainActor
    private final class Session {
        let tab: ProbeTab
        let before: HostFocus
        var outcomes: [RemoteViewInjector.Outcome] = []

        init(tab: ProbeTab) {
            self.tab = tab
            before = HostFocus.now()
        }

        /// Send one message and check that the host's focus, active app, and clipboard did not move.
        @discardableResult
        func send(_ message: RemoteViewInputMessage, file: StaticString = #filePath, line: UInt = #line) -> RemoteViewInjector.Outcome {
            let outcome = tab.injector.send(message)
            outcomes.append(outcome)
            XCTAssertEqual(HostFocus.now(), before, "host focus moved after \(message)", file: file, line: line)
            XCTAssertFalse(HostFocus.thisProcessIsFrontmost, "the browser came forward after \(message)", file: file, line: line)
            return outcome
        }

        func setValue(_ id: String, _ value: String) async throws {
            try await tab.js("document.getElementById('\(id)').value = \(Self.quoted(value)); probe.clearLog(); true")
        }

        func value(_ id: String) async throws -> String { try await tab.js("document.getElementById('\(id)').value") as? String ?? "" }

        func waitForValue(_ id: String, _ expected: String) async throws -> Bool {
            try await tab.until(2) { try await self.value(id) == expected }
        }

        func events(_ type: String) async throws -> [[String: Any]] {
            try await tab.log().filter { $0["type"] as? String == type }
        }

        static func quoted(_ value: String) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: [value]), encoding: .utf8)!.dropFirst().dropLast().description
        }
    }

    @MainActor
    private func open(presentsAsKey: Bool = true) async throws -> (ProbeServers, Session) {
        let servers = try ProbeServers()
        try await servers.start()
        let tab = ProbeTab(size: CGSize(width: 1280, height: 860), visibility: .hidden, presentsAsKey: presentsAsKey)
        try await tab.load(servers)
        return (servers, Session(tab: tab))
    }

    // spec: remote-view.input.trusted, remote-view.input.host-focus-kept (not yet in the public spec)
    @MainActor
    func testPointerScrollAndKeysArriveTrustedWithoutMovingHostFocus() async throws {
        let (servers, session) = try await open()
        let tab = session.tab
        var record: [String: Any] = [:]

        // Clicks with click counts and modifiers.
        try await tab.click("text")
        try await tab.click("panel", count: 2)
        try await tab.click("ctx", modifiers: [.shift, .option])
        let ok1 = try await tab.until { try await session.events("click").count >= 4 }
        XCTAssertTrue(ok1)
        let clicks = try await session.events("click")
        XCTAssertEqual(clicks.map { $0["detail"] as? Int }, [1, 1, 2, 1])
        XCTAssertEqual(clicks.last?["shift"] as? Bool, true)
        XCTAssertEqual(clicks.last?["alt"] as? Bool, true)
        let dblclicks = try await session.events("dblclick")
        XCTAssertEqual(dblclicks.count, 1)
        for event in try await tab.log() {
            XCTAssertEqual(event["trusted"] as? Bool, true, "untrusted \(event)")
            XCTAssertEqual(event["focus"] as? Bool, true, "page unfocused at \(event)")
        }
        let found2 = try await session.events("mousedown")
        let mousedown = try XCTUnwrap(found2.first)
        XCTAssertEqual(mousedown["active"] as? Bool, true, "no user activation")
        record["trusted_and_activated"] = true
        record["document_has_focus"] = true

        // Hover follows synthetic moves.
        let hover = try await tab.center(of: "hover")
        let epoch = tab.injector.geometry.current.epoch
        session.send(.pointer(x: hover.x, y: hover.y, button: 0, modifiers: [], phase: .move, clickCount: 0, epoch: epoch))
        let hovered = try await tab.until(1) { try await tab.js("document.getElementById('hover').matches(':hover')") as? Bool == true }
        record["hover_from_synthetic_moves"] = hovered
        XCTAssertTrue(hovered, ":hover did not follow an injected move")

        // Scroll with phases, then momentum.
        try await tab.js("probe.clearLog(); scrollTo(0, 0); true")
        session.send(.scroll(x: 600, y: 400, dx: 0, dy: 0, precise: true, phase: .began, momentum: .none, epoch: epoch))
        for _ in 0..<4 {
            session.send(.scroll(x: 600, y: 400, dx: 0, dy: -60, precise: true, phase: .changed, momentum: .none, epoch: epoch))
        }
        session.send(.scroll(x: 600, y: 400, dx: 0, dy: 0, precise: true, phase: .ended, momentum: .none, epoch: epoch))
        session.send(.scroll(x: 600, y: 400, dx: 0, dy: -20, precise: true, phase: .none, momentum: .began, epoch: epoch))
        session.send(.scroll(x: 600, y: 400, dx: 0, dy: 0, precise: true, phase: .none, momentum: .ended, epoch: epoch))
        let scrolled = try await tab.until(2) { (try await tab.js("scrollY") as? Double ?? 0) > 0 }
        XCTAssertTrue(scrolled, "injected scroll did not move the page")
        let wheels = try await session.events("wheel")
        XCTAssertFalse(wheels.isEmpty)
        XCTAssertTrue(wheels.allSatisfy { $0["trusted"] as? Bool == true })
        record["scroll_y_after"] = try await tab.js("scrollY") as? Double ?? 0
        try await tab.js("scrollTo(0, 0); true")

        // Every key in the non-text set, in a focused textarea. Tab moves focus to the next
        // field, a select, so it goes last; no password field follows the textarea.
        try await tab.click("area")
        try await tab.js("probe.clearLog(); true")
        let shortcuts: [(String, String, RemoteViewModifiers)] = [("KeyA", "a", .command), ("KeyZ", "z", .command),
                                                                  ("KeyA", "a", .control), ("KeyF", "f", [.command, .shift])]
        for (code, key, modifiers) in shortcuts {
            session.send(.key(code: code, key: key, modifiers: modifiers, down: true))
            session.send(.key(code: code, key: key, modifiers: modifiers, down: false))
        }
        let keys = RemoteViewKeyTable.nonText.keys.filter { $0 != "Tab" }.sorted() + ["Tab"]
        for code in keys {
            session.send(.key(code: code, key: code, modifiers: [], down: true))
            session.send(.key(code: code, key: code, modifiers: [], down: false))
        }
        let expectedDowns = keys.count + shortcuts.count
        let ok3 = try await tab.until(2) { try await session.events("keydown").count >= expectedDowns }
        XCTAssertTrue(ok3)
        let downs = try await session.events("keydown")
        XCTAssertEqual(downs.compactMap { $0["code"] as? String }, shortcuts.map(\.0) + keys)
        XCTAssertTrue(downs.allSatisfy { $0["trusted"] as? Bool == true })
        XCTAssertEqual(downs.prefix(4).map { $0["meta"] as? Bool }, [true, true, false, true])
        XCTAssertEqual(downs.prefix(4).map { $0["ctrl"] as? Bool }, [false, false, true, false])
        record["non_text_keys"] = keys.count
        record["key_values"] = Dictionary(uniqueKeysWithValues: downs.suffix(keys.count).compactMap { event in
            (event["code"] as? String).map { ($0, event["key"] as? String ?? "") }
        })

        // Cut, copy, and paste never reach the page or the host's pasteboard.
        try await tab.click("area")
        try await tab.js("probe.clearLog(); true")
        let clipboard: [(String, String, RemoteViewModifiers)] = [("KeyC", "c", .command), ("KeyX", "x", .command),
                                                                 ("KeyV", "v", .command), ("KeyV", "v", [.command, .option, .shift])]
        for (code, key, modifiers) in clipboard {
            XCTAssertEqual(session.send(.key(code: code, key: key, modifiers: modifiers, down: true)), .dropped("clipboard shortcut"))
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let ok4 = try await session.events("keydown").isEmpty
        XCTAssertTrue(ok4)
        XCTAssertEqual(NSPasteboard.general.changeCount, session.before.pasteboardChangeCount)

        session.send(.releaseAll)
        XCTAssertEqual(HostFocus.now(), session.before)
        QualificationRecord.set("input_pointer_scroll_keys", record)
        tab.close()
        servers.stop()
    }

    // spec: remote-view.input.text-as-characters (not yet in the public spec)
    @MainActor
    func testTextAndCompositionsArriveAsCharacters() async throws {
        let (servers, session) = try await open()
        let tab = session.tab
        try await tab.click("text")
        let ok5 = try await tab.until { try await tab.js("document.activeElement.id") as? String == "text" }
        XCTAssertTrue(ok5)

        // Twelve scripts and emoji with modifiers, each as one text message.
        let samples = ["Grüße, café", "Καλημέρα", "Привет", "مرحبا", "שלום", "नमस्ते", "สวัสดี", "你好世界", "こんにちは",
                       "안녕하세요", "ሰላም", "ཀུན་", "👍🏽👨‍👩‍👧"]
        for sample in samples {
            try await session.setValue("text", "")
            session.send(.text(sample))
            let arrived = try await session.waitForValue("text", sample)
            let got6 = try await session.value("text")
            XCTAssertTrue(arrived, "\(sample) arrived as \(got6)")
            let inputs = try await session.events("input")
            XCTAssertEqual(inputs.last?["data"] as? String, sample)
            XCTAssertEqual(inputs.last?["trusted"] as? Bool, true)
        }

        // Input-method compositions: Japanese kana to kanji, Chinese pinyin, Korean jamo, and a dead key.
        let compositions: [(String, [String], String)] = [
            ("ja", ["か", "かん", "かんじ", "漢字"], "漢字"),
            ("zh", ["n", "ni", "ni h", "ni hao", "你好"], "你好"),
            ("ko", ["ㅎ", "하", "한", "한ㄱ", "한그", "한글"], "한글"),
        ]
        var record: [String: Any] = [:]
        for (language, steps, committed) in compositions {
            try await session.setValue("text", "")
            for step in steps {
                session.send(.compose(text: step, selected: NSRange(location: (step as NSString).length, length: 0), replacement: nil))
            }
            session.send(.commitComposition)
            let arrived = try await session.waitForValue("text", committed)
            let got7 = try await session.value("text")
            XCTAssertTrue(arrived, "\(language) composition gave \(got7)")
            let types = try await tab.log().compactMap { $0["type"] as? String }.filter { $0.hasPrefix("composition") }
            XCTAssertEqual(types.first, "compositionstart", language)
            XCTAssertEqual(types.last, "compositionend", language)
            XCTAssertEqual(types.filter { $0 == "compositionupdate" }.count, steps.count, language)
            let found8 = try await session.events("compositionend")
            let end = try XCTUnwrap(found8.last)
            XCTAssertEqual(end["data"] as? String, committed)
            XCTAssertEqual(end["trusted"] as? Bool, true)
            record[language] = committed
        }
        try await session.setValue("text", "")
        session.send(.compose(text: "´", selected: NSRange(location: 1, length: 0), replacement: nil))
        session.send(.text("é"))
        let ok9 = try await session.waitForValue("text", "é")
        XCTAssertTrue(ok9)
        record["dead_key"] = "é"

        // A one-time-code and a card field are reported sensitive; their values are never reported.
        try await tab.click("otp")
        try await tab.click("cc")
        let ok10 = await tab.until { tab.nativeUI.notices.contains(.focus(kind: "text", sensitive: true)) }
        XCTAssertTrue(ok10)
        XCTAssertTrue(tab.nativeUI.notices.contains(.focus(kind: "one-time-code", sensitive: true)))
        try await tab.click("otp")
        session.send(.text("123456"))
        let ok11 = try await session.waitForValue("otp", "123456")
        XCTAssertTrue(ok11)
        XCTAssertEqual(session.outcomes.filter { $0 != .injected }, [])
        XCTAssertEqual(HostFocus.now(), session.before)
        QualificationRecord.set("input_text_and_compositions", record)
        tab.close()
        servers.stop()
    }

    // spec: remote-view.input.stale-geometry (not yet in the public spec)
    @MainActor
    func testInputAimedAtAFrameBeforeAResizeIsDropped() async throws {
        let (servers, session) = try await open()
        let tab = session.tab
        let point = try await tab.center(of: "text")
        let old = tab.injector.geometry.current.epoch
        tab.injector.resize(to: CGSize(width: 1000, height: 800))
        try await tab.js("probe.clearLog(); true")
        XCTAssertEqual(session.send(.pointer(x: point.x, y: point.y, button: 0, modifiers: [], phase: .down, clickCount: 1, epoch: old)),
                       .dropped("stale geometry"))
        XCTAssertEqual(session.send(.scroll(x: 10, y: 10, dx: 0, dy: -40, precise: true, phase: .changed, momentum: .none, epoch: old)),
                       .dropped("stale geometry"))
        // The release still arrives, so a button pressed before the resize is never held.
        XCTAssertEqual(session.send(.pointer(x: point.x, y: point.y, button: 0, modifiers: [], phase: .up, clickCount: 1, epoch: old)),
                       .injected)
        let current = tab.injector.geometry.current.epoch
        XCTAssertEqual(current, old + 1)
        let fresh = try await tab.center(of: "text")
        session.send(.pointer(x: fresh.x, y: fresh.y, button: 0, modifiers: [], phase: .down, clickCount: 1, epoch: current))
        session.send(.pointer(x: fresh.x, y: fresh.y, button: 0, modifiers: [], phase: .up, clickCount: 1, epoch: current))
        let ok12 = try await tab.until { try await session.events("mousedown").count == 1 }
        XCTAssertTrue(ok12)
        let value13 = try await session.events("mousedown").count
        XCTAssertEqual(value13, 1)
        tab.close()
        servers.stop()
    }

    /// Without the key-window override the page sees itself unfocused. Recorded for the
    /// qualification table; the host's focus stays put either way.
    @MainActor
    func testWithoutTheKeyOverrideThePageReportsNoFocus() async throws {
        let (servers, session) = try await open(presentsAsKey: false)
        let tab = session.tab
        try await tab.click("text")
        session.send(.text("abc"))
        let arrived = try await session.waitForValue("text", "abc")
        let focus = try await tab.js("document.hasFocus()") as? Bool ?? false
        QualificationRecord.set("input_without_key_override", ["document_has_focus": focus, "text_arrived": arrived])
        if let row = RemoteViewQualification.row(forMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
            XCTAssertEqual(row.needsKeyOverride, !focus)
        }
        XCTAssertEqual(HostFocus.now(), session.before)
        tab.close()
        servers.stop()
    }

    /// A password field with the override on: committed text, a composition, and whether
    /// WebKit turns on secure keyboard input for every app on the host. CI only.
    @MainActor
    func testPasswordFieldTextAndSecureInput() async throws {
        guard ProbeApplication.allowsHostWideEffects else {
            QualificationRecord.set("input_password", ["run": "CI only: secure keyboard input affects every app on the host"])
            return
        }
        let (servers, session) = try await open()
        let tab = session.tab
        try await tab.click("password")
        let ok14 = await tab.until { tab.nativeUI.notices.contains(.focus(kind: "password", sensitive: true)) }
        XCTAssertTrue(ok14)
        // WebKit turns secure keyboard input on from the field's editor state, which arrives late.
        let secureWhileFocused = await tab.until(2) { IsSecureEventInputEnabled() }
        session.send(.text("hunter2"))
        let ok15 = try await session.waitForValue("password", "hunter2")
        XCTAssertTrue(ok15)
        session.send(.compose(text: "か", selected: NSRange(location: 1, length: 0), replacement: nil))
        session.send(.commitComposition)
        let composed = try await session.waitForValue("password", "hunter2か")
        try await tab.click("text")
        // Measured, not asserted: on macOS 26 WebKit sometimes keeps secure input on after the blur.
        let offAfterBlur = await tab.until(3) { !IsSecureEventInputEnabled() }
        tab.close()
        let offAfterClose = await tab.until(3) { !IsSecureEventInputEnabled() }
        QualificationRecord.set("input_password", ["secure_input_while_focused": secureWhileFocused,
                                                   "secure_input_off_within_3s_of_blur": offAfterBlur,
                                                   "secure_input_off_within_3s_of_close": offAfterClose,
                                                   "composition_accepted": composed])
        XCTAssertTrue(offAfterClose, "secure input left on after the tab window closed")
        servers.stop()
    }
}
#endif
