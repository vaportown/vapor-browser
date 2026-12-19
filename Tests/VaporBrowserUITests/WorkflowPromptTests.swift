// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
@testable import VaporBrowserUI
import XCTest

@MainActor
final class WorkflowPromptTests: XCTestCase {
    private func window() -> HandoffTestWindow {
        NativeTestApplication.start()
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 620, height: 430),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.showOffscreen()
        return window
    }

    private func ask(_ prompt: WorkflowPrompt, in window: NSWindow) -> Task<Bool, Never> {
        Task { await prompt.ask(in: window, title: "Allow this workflow step?",
                                detail: "Profile  work\nOrigin   https://calendar.example\nAction   Click “Invite attendee”",
                                accept: "Allow once") }
    }

    // Bound each pending answer. Preparing a window or writing a PNG can take
    // longer than this under load, while the prompt is waiting for our click.
    private func resolution(_ prompt: WorkflowPrompt, _ answer: () async -> Bool) async -> Bool {
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            XCTFail("The native workflow prompt did not resolve.")
            prompt.cancel()
        }
        defer { timeout.cancel() }
        return await answer()
    }

    private func sheet(in window: NSWindow) async throws -> NSWindow {
        for _ in 0..<100 where window.attachedSheet == nil { await Task.yield() }
        return try XCTUnwrap(window.attachedSheet)
    }

    private func descendants(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(in: $0) }
    }

    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        let view = try XCTUnwrap(sheet.contentView)
        return try XCTUnwrap(descendants(in: view).compactMap { $0 as? NSButton }.first { $0.title == title })
    }

    private func saveCheckpoint(_ sheet: NSWindow, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        let view = try XCTUnwrap(sheet.contentView)
        let bitmap = try NativeCheckpoint(size: view.bounds.size)
        try bitmap.draw(view)
        try bitmap.write(to: URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name))
    }

    #if DEBUG
    // spec[ref view.browser.pin] spec[ref view.remote.biometric-presence+2]
    func testChooseWhereToWatchBeforeReviewingTheTab() async throws {
        let parent = window()
        parent.setContentSize(NSSize(width: 560, height: 388))
        let prompt = WorkflowPrompt()
        defer { prompt.cancel(); parent.close() }
        var previous: NSButton?
        for device: BrowserWatchDestination? in [nil, .phone, .mac] {
            let origin = device == .mac ? "https://board.example" : "https://studio.example"
            let started = ContinuousClock.now
            let supportsPhoneInput = device == .phone
            let answer = Task { await BrowserWatchDestination.choose(origin, in: parent, using: prompt,
                                                                     supportsPhoneInput: supportsPhoneInput) }
            defer { answer.cancel() }
            let dialog = try await sheet(in: parent)
            XCTAssertFalse(dialog.canBecomeKey)
            XCTAssertNil(dialog.defaultButtonCell)
            let view = try XCTUnwrap(dialog.contentView)
            view.layoutSubtreeIfNeeded()
            let mac = try button("This Mac", in: dialog)
            let phone = try button("Paired iPhone", in: dialog)
            let cancel = try button("Cancel", in: dialog)
            XCTAssertEqual(mac.frame.size, phone.frame.size)
            XCTAssertTrue(mac.keyEquivalent.isEmpty && phone.keyEquivalent.isEmpty)
            XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
            let labels = descendants(in: view).compactMap { ($0 as? NSTextField)?.stringValue }.joined()
            XCTAssertEqual(labels.contains("can only watch"), !supportsPhoneInput)
            XCTAssertEqual(labels.contains("Choose what to allow next"), supportsPhoneInput)
            for scope in [origin, "Nothing is shared until you approve"] {
                XCTAssertTrue(labels.contains(scope))
            }
            for item in descendants(in: view) where item is NSTextField || item is NSButton {
                XCTAssertTrue(view.bounds.contains(item.convert(item.bounds, to: view)))
            }
            if device == nil {
                XCTAssertFalse(mac.isEnabled || phone.isEnabled)
                phone.performClick(nil)
                XCTAssertTrue(parent.attachedSheet === dialog)
                try saveCheckpoint(dialog, name: "watch-device-pending.png")
                cancel.performClick(nil)
            } else {
                while !prompt.isArmed && .now < started + .seconds(5) { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertGreaterThanOrEqual(ContinuousClock.now - started, .milliseconds(500))
                XCTAssertTrue(mac.isEnabled && phone.isEnabled)
                previous?.performClick(nil)
                XCTAssertTrue(parent.attachedSheet === dialog)
                try saveCheckpoint(dialog, name: device == .phone ? "watch-device-phone.png" : "watch-device-mac.png")
                (device == .phone ? phone : mac).performClick(nil)
            }
            previous = phone
            let matched = await resolution(prompt) { await answer.value == device }
            XCTAssertTrue(matched)
        }
        XCTAssertNil(parent.attachedSheet)
    }

    // spec[ref view.remote.biometric-presence+2]
    func testChooseHowVaporUsesOneTab() async throws {
        try await chooseAccess(phone: false)
    }

    // spec[verify view.remote.input-confined]
    func testChooseHowAPairedPhoneUsesOneTab() async throws {
        try await chooseAccess(phone: true)
    }

    private func chooseAccess(phone: Bool) async throws {
        let parent = window()
        parent.setContentSize(NSSize(width: 560, height: 388))
        let prompt = WorkflowPrompt()
        defer { prompt.cancel(); parent.close() }
        var oldButton: NSButton?
        let prefix = phone ? "phone-permission" : "watch-permission"
        for expected: BrowserWatchChoice? in [nil, .watch, .tapAndScroll] {
            let origin = expected == .tapAndScroll ? "https://board.example" : "https://studio.example"
            let started = ContinuousClock.now
            let answer = Task { await BrowserWatchChoice.review(origin, in: parent, using: prompt, phone: phone) }
            defer { answer.cancel() }
            let dialog = try await sheet(in: parent)
            let view = try XCTUnwrap(dialog.contentView)
            view.layoutSubtreeIfNeeded()
            XCTAssertTrue(dialog.sheetParent === parent)
            XCTAssertFalse(dialog.canBecomeKey)
            XCTAssertNil(dialog.defaultButtonCell)
            let watch = try button("Allow watching only", in: dialog)
            let actions = try button("Allow taps and scrolling", in: dialog)
            let cancel = try button("Cancel", in: dialog)
            XCTAssertEqual(watch.frame.size, actions.frame.size)
            XCTAssertTrue(watch.keyEquivalent.isEmpty && actions.keyEquivalent.isEmpty)
            XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
            let labels = descendants(in: view).compactMap { ($0 as? NSTextField)?.stringValue }.joined()
            for scope in [origin, "two minutes", "30 seconds", "change your account", "Typing and file access stay off"] {
                XCTAssertTrue(labels.contains(scope))
            }
            if phone {
                XCTAssertTrue(labels.contains("paired iPhone"))
                XCTAssertTrue(labels.contains("Keep this tab visible"))
                XCTAssertFalse(labels.contains("Switch to Vapor"))
            }
            for item in descendants(in: view) where item is NSTextField || item is NSButton {
                XCTAssertTrue(view.bounds.contains(item.convert(item.bounds, to: view)))
            }
            if expected == nil {
                XCTAssertFalse(prompt.isArmed)
                XCTAssertFalse(watch.isEnabled || actions.isEnabled)
                actions.performClick(nil)
                try saveCheckpoint(dialog, name: "\(prefix)-pending.png")
                XCTAssertTrue(parent.attachedSheet === dialog)
                cancel.performClick(nil)
                oldButton = actions
            } else {
                let deadline = started + .seconds(5)
                while !prompt.isArmed && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertGreaterThanOrEqual(ContinuousClock.now - started, .milliseconds(500))
                XCTAssertTrue(watch.isEnabled && actions.isEnabled)
                oldButton?.performClick(nil)
                XCTAssertTrue(parent.attachedSheet === dialog)
                try saveCheckpoint(dialog, name: expected == .watch
                    ? "\(prefix)-choices.png" : "\(prefix)-new-tab.png")
                oldButton = watch
                (expected == .watch ? watch : actions).performClick(nil)
            }
            let matched = await resolution(prompt) { await answer.value == expected }
            XCTAssertTrue(matched)
        }
        XCTAssertNil(parent.attachedSheet)
    }
    #endif

    func testReviewThenAllowOneRequestAndCancelTheNext() async throws {
        let parent = window()
        let prompt = WorkflowPrompt()
        defer { prompt.cancel(); parent.close() }
        let first = ask(prompt, in: parent)
        let dialog = try await sheet(in: parent)
        XCTAssertTrue(dialog.sheetParent === parent)
        XCTAssertFalse(dialog.canBecomeKey, "The synthetic window stays offscreen and cannot take keyboard focus.")
        let view = try XCTUnwrap(dialog.contentView)
        view.layoutSubtreeIfNeeded()
        let accept = try button("Allow once", in: dialog)
        let cancel = try button("Cancel", in: dialog)
        XCTAssertEqual(accept.keyEquivalent, "")
        XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
        XCTAssertNil(dialog.defaultButtonCell)
        for item in descendants(in: view) where item is NSTextField || item is NSButton {
            XCTAssertTrue(view.bounds.contains(item.convert(item.bounds, to: view)), "Review content must be visible in full")
        }
        try saveCheckpoint(dialog, name: "05-workflow-confirmation.png")
        let overlapping = await resolution(prompt) {
            await prompt.ask(in: parent, title: "Second request", detail: "Different operation", accept: "Allow")
        }
        XCTAssertFalse(overlapping)
        accept.performClick(nil)
        let allowed = await resolution(prompt) { await first.value }
        XCTAssertTrue(allowed)

        let next = ask(prompt, in: parent)
        let retry = try await sheet(in: parent)
        try button("Cancel", in: retry).performClick(nil)
        let declined = await resolution(prompt) { await next.value }
        XCTAssertFalse(declined)
        XCTAssertTrue(parent.isVisible)
    }

    func testTaskCancellationAndClosingParentResolveWithoutApproval() async throws {
        let parent = window()
        let prompt = WorkflowPrompt()
        defer { prompt.cancel(); parent.close() }
        let interrupted = ask(prompt, in: parent)
        _ = try await sheet(in: parent)
        interrupted.cancel()
        let cancelled = await resolution(prompt) { await interrupted.value }
        XCTAssertFalse(cancelled)
        let retry = ask(prompt, in: parent)
        _ = try await sheet(in: parent)
        parent.close()
        let closed = await resolution(prompt) { await retry.value }
        XCTAssertFalse(closed)
    }

    // A write review waits for the presenter, which reads presence first. Synthetic presence
    // readings stand in for the probe; the window stays offscreen and never takes focus.
    func testWriteReviewWaitsForPresenceThenAsksOnWindowShownWithoutFocus() async throws {
        let parent = window()
        let prompt = WorkflowPrompt()
        defer { prompt.cancel(); parent.close() }
        let policy = PresentationPolicy()
        func decide(_ facts: PresenceFacts) -> PresentationDecision {
            policy.decide(PresenceClassifier.classify(facts), now: false, browserIsActive: false, typingWaited: 0)
        }

        // Screen locked: the presenter holds the window, so the review is never shown and never declined.
        parent.orderOut(nil)
        XCTAssertEqual(decide(PresenceFacts(locked: true)), .waitForReturn("screen locked"))
        let locked = await prompt.reviewWhenShown(
            in: parent, title: "Confirm write", detail: "Send one message", accept: "Confirm write",
            timeout: .milliseconds(150), poll: .milliseconds(10), stillWanted: { true },
            waitingReason: { "waiting for the person to return: screen locked" })
        XCTAssertEqual(locked, .notShown("waiting for the person to return: screen locked"))
        XCTAssertNil(parent.attachedSheet)

        // The handoff ends while the window is still held: stop at once.
        let ended = await prompt.reviewWhenShown(
            in: parent, title: "Confirm write", detail: "Send one message", accept: "Confirm write",
            timeout: .seconds(5), poll: .milliseconds(10), stillWanted: { false }, waitingReason: { nil })
        XCTAssertEqual(ended, .notShown("the review ended before the window was shown"))

        // The caller gives up after the sheet attached: the person never answered, so it is not a decline.
        parent.showOffscreen()
        let abandoned = Task {
            await prompt.review(in: parent, title: "Confirm write", detail: "Send one message", accept: "Confirm write")
        }
        _ = try await sheet(in: parent)
        abandoned.cancel()
        let abandonedAnswer = await abandoned.value
        XCTAssertEqual(abandonedAnswer, .notShown("the review was cancelled before the person answered"))
        XCTAssertNil(parent.attachedSheet)

        // Video, then a call: the presenter shows the window without focus or behind. The review
        // attaches to it, so the sheet is on the window when the person looks. The person approves
        // the first and cancels the second, which is a decline because they saw it.
        for (facts, choice) in [(PresenceFacts(video: ["IINA"]), "Confirm write"), (PresenceFacts(camera: true), "Cancel")] {
            parent.orderOut(nil)
            let review = Task {
                await prompt.reviewWhenShown(
                    in: parent, title: "Confirm write", detail: "Send one message", accept: "Confirm write",
                    timeout: .seconds(5), armAfter: .milliseconds(100), poll: .milliseconds(10), stillWanted: { true },
                    waitingReason: { nil })
            }
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertNil(parent.attachedSheet, "No review before the window is shown")
            switch decide(facts) {
            case .showWithoutFocus, .showBehind: parent.showOffscreen()
            case let other: XCTFail("Unexpected decision \(other) for \(facts)")
            }
            // The review polls for the window, so wait on the clock rather than a fixed number of yields.
            let deadline = ContinuousClock.now + .seconds(3)
            while parent.attachedSheet == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            let dialog = try XCTUnwrap(parent.attachedSheet)
            XCTAssertTrue(dialog.sheetParent === parent)
            XCTAssertFalse(parent.isKeyWindow)
            if choice != "Cancel" {
                try button(choice, in: dialog).performClick(nil)
                XCTAssertTrue(parent.attachedSheet === dialog, "Confirm write is not armed yet")
                while !prompt.isArmed { try await Task.sleep(for: .milliseconds(10)) }
            }
            try button(choice, in: dialog).performClick(nil)
            let answer = await review.value
            XCTAssertEqual(answer, choice == "Cancel" ? .declined : .accepted)
        }
    }

    func testHiddenParentIsNotShownAndUnrenderableReviewIsDeclined() async {
        let parent = window()
        let prompt = WorkflowPrompt()
        defer { prompt.cancel(); parent.close() }
        for detail in [String(repeating: "line\n", count: 90), "scope\u{202e}reversed", "", "one\0two"] {
            let result = await resolution(prompt) {
                await prompt.ask(in: parent, title: "Review", detail: detail, accept: "Allow")
            }
            XCTAssertFalse(result)
            let refused = await prompt.review(in: parent, title: "Review", detail: detail, accept: "Allow")
            XCTAssertEqual(refused, .declined, "Asking again cannot show it")
            XCTAssertNil(parent.attachedSheet)
        }
        parent.orderOut(nil)
        let result = await resolution(prompt) {
            await prompt.ask(in: parent, title: "Review", detail: "Click the button", accept: "Allow")
        }
        XCTAssertFalse(result)
        // A caller that must tell an unseen review from a decline can.
        let unseen = await prompt.review(in: parent, title: "Review", detail: "Click the button", accept: "Allow")
        XCTAssertEqual(unseen, .notShown("the window is not on screen"))
        XCTAssertNil(parent.attachedSheet)
    }
}
