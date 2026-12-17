// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import WebKit
import XCTest

// Share the stateless view with the other page reads, but load an entirely
// new document before installing the query counters.
extension PageConditionTests {
    func testScopedSnapshotResolvesLabelsOncePerDocumentAndClearsOldRefs() async throws {
        let view = takePage(.condition)
        let originalFrame = view.frame
        defer { view.frame = originalFrame }
        view.frame = CGRect(x: 0, y: 0, width: 560, height: 380)
        try await loadPage(view, description: "Fresh snapshot fixture loaded") {
            view.loadHTMLString("""
            <label for="a:b">Outside</label><label for="a:b">Second</label>
            <label for="b">Override</label><label for="c"></label><label for="c">Late</label>
            <button data-vapor-ref="@e99">Outside</button>
            <main><input id="a:b"><input id="b" aria-label="Preferred" disabled>
            <input id="c" placeholder="Fallback"><input type="hidden"><button hidden>Hidden</button>
            <button role="button" id="d">Save</button><button id="e">Extra</button></main>
            """, baseURL: nil)
        }
        let fresh = try await view.evaluateJavaScript("typeof window.lookups === 'undefined'")
        XCTAssertEqual(fresh as? Bool, true)
        _ = try await view.evaluateJavaScript("""
        window.lookups = 0;
        for (const method of ['querySelector','querySelectorAll']) {
          const original = document[method].bind(document);
          document[method] = selector => {
            if (selector.startsWith('label')) window.lookups++;
            return original(selector);
          };
        }
        true
        """)
        func capture(_ selector: String, limit: Int) async throws -> RawSnapshotPayload {
            let result = try await view.evaluateJavaScript(snapshotExtractionJS(selector: selector, maxElements: limit))
            let json = try XCTUnwrap(result as? String)
            return try JSONDecoder().decode(RawSnapshotPayload.self, from: Data(json.utf8))
        }
        let first = try await capture("main", limit: 4)
        XCTAssertEqual(first.totalElementCount, 5)
        XCTAssertEqual(first.elements.map(\.name), ["Outside", "Preferred", "Fallback", "Save"])
        XCTAssertEqual(first.elements.map(\.ref), ["@e1", "@e2", "@e3", "@e4"])
        XCTAssertEqual(first.elements.map(\.disabled), [false, true, false, false])
        let reads = try await view.evaluateJavaScript("window.lookups")
        XCTAssertLessThanOrEqual(try XCTUnwrap(reads as? Int), 1)
        let marked = try await view.evaluateJavaScript("[...document.querySelectorAll('[data-vapor-ref]')].map(el => el.id)")
        XCTAssertEqual(marked as? [String], ["a:b", "b", "c", "d"])
        _ = try await view.evaluateJavaScript("document.querySelector('label').textContent='Changed'")
        let next = try await capture("main", limit: 1)
        XCTAssertEqual(next.elements.map(\.name), ["Changed"])
        let empty = try await capture("article", limit: 1)
        XCTAssertEqual(empty.totalElementCount, 0)
        let remaining = try await view.evaluateJavaScript("document.querySelectorAll('[data-vapor-ref]').length")
        XCTAssertEqual(remaining as? Int, 0)
    }
}
