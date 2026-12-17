// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserUI
import WebKit
import XCTest

@MainActor
final class PageConditionTests: StatelessPageTestCase {
    private func page() async throws -> WKWebView {
        let view = takePage(.condition)
        let generation = UUID().uuidString
        try await loadPage(view, description: "Fresh condition fixture loaded") {
            view.loadHTMLString("<body data-generation='\(generation)'><p>Processing</p><input type=checkbox>", baseURL: nil)
        }
        let ready = try await view.evaluateJavaScript("""
            document.body.dataset.generation === '\(generation)' &&
                !!document.querySelector('input') && !document.querySelector('input').checked &&
                document.querySelector('p').textContent === 'Processing'
            """)
        XCTAssertEqual(ready as? Bool, true)
        return view
    }

    func testMatchBetweenPollsRequiresBothSelectorAndText() async throws {
        let view = try await page()
        let condition = PageCondition(selector: "p.ready", text: "Complete")
        let absent = try await condition.wait(in: view, until: .now + .milliseconds(120)) {}
        XCTAssertFalse(absent)
        _ = try await view.evaluateJavaScript("document.querySelector('p').className = 'ready'")
        let partial = try await condition.wait(in: view, until: .now + .milliseconds(120)) {}
        XCTAssertFalse(partial)

        // Queue two edits in the same turn immediately after installing the
        // observer. No second native query can see the intermediate text.
        var pulse: Task<Void, Error>?
        let matched = try await condition.wait(in: view, until: .now + .seconds(3)) {
            guard pulse == nil else { return }
            pulse = Task { @MainActor in
                _ = try await view.callAsyncJavaScript("""
                    const p = document.querySelector('p');
                    p.firstChild.data = 'Complete';
                    await Promise.resolve();
                    p.firstChild.data = 'Gone';
                    """, arguments: [:], in: nil, contentWorld: .page)
            }
        }
        try await pulse?.value
        XCTAssertTrue(matched)
        let current = try await view.evaluateJavaScript("document.querySelector('p').innerText")
        XCTAssertEqual(current as? String, "Gone")
    }

    func testMinimumWaitSchedulesAProbeBeforeTheDeadline() {
        let start = ContinuousClock.now
        let deadline = start + .milliseconds(100)
        let last = start + .milliseconds(80)
        XCTAssertEqual(PageCondition.nextCheck(after: start, until: deadline), last)
        XCTAssertEqual(PageCondition.nextCheck(after: start + .milliseconds(15), until: deadline), last)
        XCTAssertNil(PageCondition.nextCheck(after: last, until: deadline))
        XCTAssertNil(PageCondition.nextCheck(after: deadline, until: deadline))
        XCTAssertEqual(PageCondition.nextCheck(after: start, until: start + .seconds(2)), deadline)
        XCTAssertEqual(PageCondition.nextCheck(after: start, until: start + .milliseconds(50)),
                       start + .milliseconds(30))
    }

    func testActionCanObserveAnOpenShadowRootInItsOwnWorld() async throws {
        let view = try await page()
        let value = #"A "quoted" input [1]"#
        for late in [false, true] {
            _ = try await view.callAsyncJavaScript("""
                const host = document.createElement('div');
                document.body.replaceChildren(host);
                if (!late) host.attachShadow({mode: 'open'});
                // Signal a single pulse once the predicate has seen a root.
                // Neither the document nor the next fallback can see it.
                host.addEventListener('sampled', () => queueMicrotask(async () => {
                    host.shadowRoot.textContent = value;
                    await Promise.resolve();
                    host.shadowRoot.textContent = 'Done';
                }), {once: true});
                """, arguments: ["late": late, "value": value], in: nil, contentWorld: .page)
            let condition = PageCondition(
                world: .world(name: "town.vapor.fixture"),
                arguments: ["expected": value],
                setup: "const host = document.querySelector('div');",
                predicate: """
                const root = host.shadowRoot;
                if (!root) return false;
                observe?.(root);
                host.dispatchEvent(new Event('sampled'));
                return root.textContent === expected;
                """
            )
            var attach: Task<Void, Error>?
            let ready = try await condition.wait(in: view, until: .now + .seconds(2)) {
                guard late, attach == nil else { return }
                // Attaching a shadow root alone fires no document mutation.
                attach = Task { @MainActor in
                    _ = try await view.evaluateJavaScript("void document.querySelector('div').attachShadow({mode: 'open'})")
                }
            }
            try await attach?.value
            XCTAssertTrue(ready, "late attachment = \(late)")
        }
    }

    func testRechecksUnobservedPropertiesAndReplacementDocument() async throws {
        let view = try await page()
        var update: Task<Void, Error>?
        // The property change after the first query fires no mutation or input
        // event. Do not require a particular round-trip time from WebKit here.
        let checked = try await PageCondition(selector: ":checked", text: nil).wait(in: view, until: .now + .seconds(3)) {
            if update == nil {
                update = Task { @MainActor in
                    _ = try await view.evaluateJavaScript("document.querySelector('input').checked = true")
                }
            }
        }
        try await update?.value
        XCTAssertTrue(checked)
        let next = PageCondition(selector: "h1", text: "Second")
        var navigating = false
        let loaded = try await next.wait(in: view, until: .now + .seconds(5)) {
            if !navigating {
                navigating = true
                Task { @MainActor in _ = view.loadHTMLString("<h1>Second</h1>", baseURL: nil) }
            }
        }
        XCTAssertTrue(loaded)
    }

    func testInvalidSelectorAndInterruptedWait() async throws {
        let view = try await page()
        let invalid = try await PageCondition(selector: "[", text: nil).wait(in: view, until: .now + .milliseconds(120)) {}
        XCTAssertFalse(invalid)
        enum Interrupted: Error { case closed }
        var checks = 0
        do {
            _ = try await PageCondition(selector: "p", text: "Processing").wait(in: view, until: .now + .seconds(2)) {
                checks += 1
                if checks > 1 { throw Interrupted.closed }
            }
            XCTFail("A match must revalidate tab ownership")
        } catch Interrupted.closed {}
        let task = Task {
            try await PageCondition(selector: "#never", text: nil).wait(in: view, until: .now + .seconds(2)) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled wait must throw")
        } catch is CancellationError {}
    }
}
