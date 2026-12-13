// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserUI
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

    func testHiddenParentOrUnrenderableReviewIsDeclined() async {
        let parent = window()
        let prompt = WorkflowPrompt()
        defer { prompt.cancel(); parent.close() }
        for detail in [String(repeating: "line\n", count: 90), "scope\u{202e}reversed", "", "one\0two"] {
            let result = await resolution(prompt) {
                await prompt.ask(in: parent, title: "Review", detail: detail, accept: "Allow")
            }
            XCTAssertFalse(result)
            XCTAssertNil(parent.attachedSheet)
        }
        parent.orderOut(nil)
        let result = await resolution(prompt) {
            await prompt.ask(in: parent, title: "Review", detail: "Click the button", accept: "Allow")
        }
        XCTAssertFalse(result)
    }
}
