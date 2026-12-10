// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import CoreGraphics
import XCTest
@testable import VaporBrowserRemoteView

final class RemoteViewInputModelTests: XCTestCase {
    func testInputAimedAtAnOlderGeometryIsDroppedOrMappedAndClamped() {
        var map = RemoteViewGeometryMap(RemoteViewGeometry(epoch: 1, size: CGSize(width: 400, height: 800)))
        XCTAssertEqual(map.decide(point: CGPoint(x: 10, y: 20), epoch: 1, isRelease: false), .deliver(CGPoint(x: 10, y: 20)))
        XCTAssertEqual(map.decide(point: CGPoint(x: 400, y: 20), epoch: 1, isRelease: false), .drop)
        map.resize(to: CGSize(width: 800, height: 400))
        XCTAssertEqual(map.current.epoch, 2)
        // A press aimed at the old frame lands on content that moved.
        XCTAssertEqual(map.decide(point: CGPoint(x: 100, y: 100), epoch: 1, isRelease: false), .drop)
        // A release goes through the old frame's geometry, so no button stays held.
        XCTAssertEqual(map.decide(point: CGPoint(x: 100, y: 400), epoch: 1, isRelease: true), .deliver(CGPoint(x: 200, y: 200)))
        XCTAssertEqual(map.decide(point: CGPoint(x: 399, y: 799), epoch: 1, isRelease: true), .deliver(CGPoint(x: 798, y: 399)))
        // An epoch the view never had, or one from the future, is dropped.
        XCTAssertEqual(map.decide(point: CGPoint(x: 1, y: 1), epoch: 9, isRelease: true), .drop)
        for _ in 0..<20 { map.resize(to: CGSize(width: 10, height: 10)) }
        XCTAssertEqual(map.decide(point: CGPoint(x: 1, y: 1), epoch: 1, isRelease: true), .drop)
    }

    func testClipboardShortcutsAreDroppedOnEveryLayout() {
        for code in ["KeyX", "KeyC", "KeyV"] {
            for modifiers: RemoteViewModifiers in [[.command], [.command, .shift], [.command, .option, .shift], [.command, .control]] {
                XCTAssertEqual(RemoteViewKeyTable.decide(code: code, key: code.suffix(1).lowercased(), modifiers: modifiers), .dropClipboard)
            }
        }
        // Dvorak: the key labelled C sits where QWERTY has I, and the physical C key types J.
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "KeyI", key: "c", modifiers: .command), .dropClipboard)
        // The physical C key is dropped too, whatever it types on the viewer.
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "KeyC", key: "j", modifiers: .command), .dropClipboard)
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "KeyV", key: "V", modifiers: [.command, .shift]), .dropClipboard)
    }

    func testOnlyNonTextKeysAndShortcutsAreInjected() {
        for code in ["Enter", "Tab", "Escape", "Backspace", "Delete", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight",
                     "Home", "End", "PageUp", "PageDown"] + (1...12).map({ "F\($0)" }) {
            guard case .inject = RemoteViewKeyTable.decide(code: code, key: code, modifiers: []) else {
                return XCTFail("\(code) is not injected")
            }
        }
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "KeyA", key: "a", modifiers: []), .dropText)
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "KeyA", key: "a", modifiers: .shift), .dropText)
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "KeyA", key: "a", modifiers: .command),
                       .inject(RemoteViewKey(virtualKeyCode: 0x00, characters: "a")))
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "KeyZ", key: "z", modifiers: .command),
                       .inject(RemoteViewKey(virtualKeyCode: 0x06, characters: "z")))
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "Digit1", key: "1", modifiers: .control),
                       .inject(RemoteViewKey(virtualKeyCode: 0x12, characters: "1")))
        // On Dvorak, D sits on QWERTY's H key: the shortcut is Command-D.
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "KeyH", key: "d", modifiers: .command),
                       .inject(RemoteViewKey(virtualKeyCode: 0x04, characters: "d")))
        XCTAssertEqual(RemoteViewKeyTable.decide(code: "IntlBackslash", key: "§", modifiers: .command), .dropUnknown)
        XCTAssertEqual(Set(RemoteViewKeyTable.printable.values.map(\.virtualKeyCode)).count, 36)
    }

    func testAStillPageSendsNothingAfterItsLastFrame() {
        var pacer = RemoteViewFramePacer()
        XCTAssertEqual(pacer.next().at, 0)
        pacer.took(at: 0, changed: true)
        // No hints: floor checks every half second; an unchanged thumbnail sends no frame.
        XCTAssertEqual(pacer.next().at, 0.5)
        XCTAssertTrue(pacer.next().floorCheck)
        pacer.took(at: 0.5, changed: false)
        XCTAssertEqual(pacer.next().at, 1.0)
        // A hint asks for the next frame one display frame later, then the interval falls off.
        pacer.hint()
        XCTAssertEqual(pacer.next().at, 0.5 + 1.0 / 60, accuracy: 1e-9)
        XCTAssertFalse(pacer.next().floorCheck)
        var time = 0.5 + 1.0 / 60
        var intervals: [Double] = []
        for _ in 0..<6 {
            pacer.took(at: time, changed: true)
            pacer.hint()
            let next = pacer.next().at
            intervals.append(next - time)
            time = next
        }
        XCTAssertEqual(intervals.last ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertEqual(intervals, intervals.sorted())
        pacer.took(at: time, changed: true)
        XCTAssertTrue(pacer.next().floorCheck)
    }

    func testCompositionsIntoAPasswordFieldAreRefused() {
        let compose = RemoteViewInputMessage.compose(text: "か", selected: NSRange(location: 1, length: 0), replacement: nil)
        XCTAssertEqual(RemoteViewTextPolicy.refusal(for: compose, focusKind: "password"), "composition into a password field")
        XCTAssertEqual(RemoteViewTextPolicy.refusal(for: .commitComposition, focusKind: "password"), "composition into a password field")
        XCTAssertNil(RemoteViewTextPolicy.refusal(for: .text("hunter2"), focusKind: "password"))
        // Fails closed: no focus report yet.
        XCTAssertEqual(RemoteViewTextPolicy.refusal(for: compose, focusKind: nil), "composition before the focused field is known")
        XCTAssertEqual(RemoteViewTextPolicy.refusal(for: .commitComposition, focusKind: nil), "composition before the focused field is known")
        XCTAssertNil(RemoteViewTextPolicy.refusal(for: .text("x"), focusKind: nil))
        for kind in ["text", "one-time-code", "textarea", "contenteditable"] {
            XCTAssertNil(RemoteViewTextPolicy.refusal(for: compose, focusKind: kind))
        }
    }

    func testTheHostPacesSnapshotsInBurstsWithAFloorCheck() {
        var pacer = RemoteViewSnapshotPacer()
        XCTAssertEqual(pacer.next(now: 0).step, .frame)
        pacer.took(at: 0, step: .frame, changed: true)
        // The first frame changed, so a burst runs for 300 ms at no more than 30 a second.
        XCTAssertEqual(pacer.next(now: 0.01).at, 1.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(pacer.next(now: 0.01).step, .frame)
        // Still frames until the burst ends; then floor checks every 250 ms while controlling.
        var time = 1.0 / 30
        while pacer.next(now: time).step == .frame {
            pacer.took(at: time, step: .frame, changed: false)
            time += 1.0 / 30
        }
        XCTAssertEqual(time, 0.3, accuracy: 0.04)
        let check = pacer.next(now: time)
        XCTAssertEqual(check.step, .floorCheck)
        XCTAssertEqual(check.at - pacer.last!, 0.25, accuracy: 1e-9)
        pacer.took(at: check.at, step: .floorCheck, changed: false)
        XCTAssertEqual(pacer.next(now: check.at).step, .floorCheck)
        // Watchers only: every 500 ms.
        pacer.controlling = false
        XCTAssertEqual(pacer.next(now: check.at).at - check.at, 0.5, accuracy: 1e-9)
        // An input starts a burst at once.
        pacer.poke(at: check.at + 0.1)
        XCTAssertEqual(pacer.next(now: check.at + 0.1).step, .frame)
        XCTAssertEqual(pacer.next(now: check.at + 0.1).at, check.at + 0.1, accuracy: 1e-9)
        // A floor check that finds a change starts one too.
        var watched = RemoteViewSnapshotPacer(controlling: false)
        watched.took(at: 0, step: .frame, changed: false)
        XCTAssertEqual(watched.next(now: 0.1).step, .floorCheck)
        watched.took(at: 0.5, step: .floorCheck, changed: true)
        XCTAssertEqual(watched.next(now: 0.5).step, .frame)
    }
}
#endif
