// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit
import XCTest

@MainActor
final class SessionArticleTests: XCTestCase {
    private final class Load: NSObject, WKNavigationDelegate {
        let done: XCTestExpectation
        init(_ done: XCTestExpectation) { self.done = done }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done.fulfill() }
    }

    func testReaderUsesOnlyTheSelectedDocumentAndSkipsPageControls() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NativeTestApplication.start()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        defer { page.stopLoading() }
        let url = try XCTUnwrap(URL(string: "https://example.org/guides/1"))
        let loaded = expectation(description: "Synthetic article loaded")
        let navigation = Load(loaded)
        page.navigationDelegate = navigation
        page.loadSimulatedRequest(
            URLRequest(url: url),
            responseHTML: """
                <meta charset="utf-8">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
                <title>Site</title><link rel="canonical" href="https://invalid.example/replaced">
                <nav>Omit navigation</nav><main><article>
                <h1>A meadow</h1><p>Look at <strong>daisies</strong> in <a href="/field">the field</a>.</p>
                <aside>Omit this ad</aside><p style="display:none">Omit hidden text</p>
                <section contenteditable>Omit this draft</section><form>Omit this form<input value="Omit"></form>
                <h2>Species</h2><ul><li>Oak</li><li>Pine</li></ul>
                <pre><code>let x = 3</code></pre>
                <a href="/join?access=omit">signup</a><a href="data:text/plain,omit">hidden address</a>
                <table><tr><th>Name</th><th>Count</th></tr><tr><td>A</td><td>1</td></tr></table>
                </article></main><script>window.JSON.stringify = () => "Omit page code"</script>
                """)
        await fulfillment(of: [loaded], timeout: 8)
        func extract(_ expected: String) async throws -> String? {
            try await page.callAsyncJavaScript(
                SessionArticle.script, arguments: ["expected": expected],
                in: nil, contentWorld: .world(name: "VaporReader")) as? String
        }
        let extracted = try await extract(url.absoluteString)
        let text = try XCTUnwrap(extracted)
        let article = try XCTUnwrap(SessionArticle(documentId: UUID().uuidString, address: url, extraction: text))
        XCTAssertEqual(article.url, url.absoluteString)
        XCTAssertEqual(article.title, "A meadow")
        for expected in [
            "# A meadow", "**daisies**", "[the field](<https://example.org/field>)",
            "## Species", "- Pine", "let x = 3", "| Name | Count |", "| A | 1 |",
        ] {
            XCTAssertTrue(article.markdown.contains(expected), article.markdown)
        }
        XCTAssertFalse(article.markdown.lowercased().contains("omit"))
        _ = try await page.evaluateJavaScript("history.pushState(null, '', '/guides/2')")
        let stale = try await extract(url.absoluteString)
        XCTAssertNil(stale)
    }

    func testNoMailboxOrAccessAddressesAndNoEmptyOrOversizedPage() throws {
        for raw in [
            "https://example.org/mail", "https://example.org/story?token=omit",
            "https://example.org/story#omit", "file:///private/story", "https://a:b@example.org/story",
        ] {
            XCTAssertNil(SessionArticle.source(try XCTUnwrap(URL(string: raw))))
        }
        let address = try XCTUnwrap(URL(string: "https://example.org/guide"))
        for text in [#"{"title":"No content","markdown":" "}"#, String(repeating: "a", count: 1024 * 1024 + 1)] {
            XCTAssertNil(SessionArticle(documentId: UUID().uuidString, address: address, extraction: text))
        }
    }
}
