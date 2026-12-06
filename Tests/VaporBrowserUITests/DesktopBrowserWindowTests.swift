import AppKit
import QuartzCore
import WebKit
import XCTest
@testable import VaporBrowserUI

final class DesktopBrowserWindowTests: XCTestCase {
    @MainActor
    func testAddressNavigationAndRecovery() async throws {
        NSApplication.shared.finishLaunching()
        let start = try XCTUnwrap(URL(string: "http://preview.example.invalid/start"))
        let restored = try XCTUnwrap(URL(string: "https://recovery.example.invalid/recovered"))
        let pages = [
            start: page(title: "Fixture", heading: "Vapor Browser fixture"),
            restored: page(title: "Recovered", heading: "You’re back online"),
        ]
        var requests: [URL] = []

        let controller = DesktopBrowserWindowController(dataStore: .nonPersistent(), offscreen: true) { webView, request in
            guard let url = request.url, let html = pages[url] else {
                XCTFail("The journey requested an unexpected address.")
                return nil
            }
            requests.append(url)
            return webView.loadSimulatedRequest(request, responseHTML: html)
        }
        defer { controller.window.close() }
        controller.show()
        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(controller.window.canBecomeKey)
        XCTAssertFalse(controller.window.canBecomeMain)
        XCTAssertLessThan(controller.window.frame.maxX, 0)
        XCTAssertTrue(controller.addressField.isEditable)
        XCTAssertEqual(controller.addressField.stringValue, "")
        XCTAssertFalse(controller.webView.configuration.websiteDataStore.isPersistent)
        try await waitUntil("laying out the address field") {
            controller.window.contentView?.layoutSubtreeIfNeeded()
            return controller.addressField.bounds.width > 0 && controller.toolbar.bounds.height > 0
        }
        try await capture(controller, named: "01-address-on-launch.png")

        controller.addressField.stringValue = start.absoluteString
        controller.submitAddress()
        try await waitForPage("Fixture", controller: controller)
        XCTAssertEqual(requests, [start])
        XCTAssertEqual(controller.webView.url, start)
        XCTAssertEqual(controller.addressField.stringValue, start.absoluteString)
        XCTAssertFalse(controller.webView.isHidden)
        try await capture(controller, named: "02-page-open.png")

        controller.window.setContentSize(controller.window.contentMinSize)
        controller.addressField.stringValue = "file:///private/unsupported"
        controller.submitAddress()
        XCTAssertEqual(requests, [start])
        XCTAssertEqual(controller.webView.url, start)
        XCTAssertEqual(controller.statusLabel.stringValue, "Enter a valid HTTP or HTTPS address.")
        XCTAssertFalse(controller.statusLabel.isHidden)
        XCTAssertTrue(controller.window.makeFirstResponder(nil))
        XCTAssertNil(controller.addressField.currentEditor())
        try await waitUntil("restoring the committed address") { controller.addressField.stringValue == start.absoluteString }
        XCTAssertFalse(controller.statusLabel.isHidden, "Returning focus to the rendered page keeps the error visible.")
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.toolbar.hasAmbiguousLayout)
        try await capture(controller, named: "03-unsupported-address.png")

        XCTAssertTrue(controller.open(restored))
        try await waitForPage("Recovered", controller: controller)
        XCTAssertEqual(requests, [start, restored])
        XCTAssertEqual(controller.webView.url, restored)
        XCTAssertEqual(controller.addressField.stringValue, restored.absoluteString)
        XCTAssertTrue(controller.statusLabel.isHidden)
        XCTAssertFalse(controller.webView.isHidden)
        try await capture(controller, named: "04-recovered.png")
    }

    @MainActor
    func testExternalURLsMustHaveWebSchemeAndHostWithoutCredentials() throws {
        for value in ["https://example.com/path", "http://localhost:5555/", "https://[::1]/"] {
            XCTAssertTrue(DesktopBrowserWindowController.accepts(try XCTUnwrap(URL(string: value))), value)
        }
        for value in ["file:///tmp/page", "about:blank", "http:/missing", "https://user:pass@example.com"] {
            XCTAssertFalse(DesktopBrowserWindowController.accepts(try XCTUnwrap(URL(string: value))), value)
        }
    }

    @MainActor
    private func waitForPage(_ title: String, controller: DesktopBrowserWindowController) async throws {
        try await waitUntil("loading \(title), url=\(controller.webView.url?.absoluteString ?? "nil")", timeout: 5) {
            (!controller.webView.isLoading && controller.webView.title == title) ||
                !controller.statusLabel.isHidden
        }
        if controller.webView.title != title {
            throw DesktopFixtureError.navigation(controller.statusLabel.stringValue)
        }
    }

    private func page(title: String, heading: String) -> String {
        """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <link rel="icon" href="data:,">
        <title>\(title)</title>
        <style>body{margin:34px;background:#f6f4ee;color:#222;font:16px -apple-system}h1{font-size:26px}</style>
        <h1>\(heading)</h1><p>Sample page for the standalone browser journey.</p>
        """
    }

    @MainActor
    private func waitUntil(_ operation: @autoclosure () -> String, timeout: TimeInterval = 3, _ ready: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !ready() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !ready() { throw DesktopFixtureError.timeout(operation()) }
    }

    @MainActor
    private func capture(_ controller: DesktopBrowserWindowController, named name: String) async throws {
        guard let output = ProcessInfo.processInfo.environment["RA_WALK_DIR"] else { return }
        let content = try XCTUnwrap(controller.window.contentView)
        content.layoutSubtreeIfNeeded()
        let toolbar = controller.toolbar
        let page = controller.webView
        var pageSnapshot: Result<NSImage, Error>?
        if let url = page.url, DesktopBrowserWindowController.accepts(url), !page.isHidden {
            page.takeSnapshot(with: nil) { image, error in
                if let image { pageSnapshot = .success(image) }
                else { pageSnapshot = .failure(error ?? DesktopFixtureError.timeout("capturing \(name)")) }
            }
            try await waitUntil("capturing \(name)") { pageSnapshot != nil }
        }
        let imageForPage = try pageSnapshot?.get()
        if let imageForPage {
            let pixels = try XCTUnwrap(imageForPage.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            let background = try XCTUnwrap(pixels.colorAt(x: pixels.pixelsWide - 30, y: pixels.pixelsHigh - 30)?.usingColorSpace(.sRGB))
            XCTAssertEqual(background.redComponent, 246.0 / 255, accuracy: 0.04)
            XCTAssertEqual(background.greenComponent, 244.0 / 255, accuracy: 0.04)
            XCTAssertEqual(background.blueComponent, 238.0 / 255, accuracy: 0.04)
        }
        content.displayIfNeeded()
        let chrome = try XCTUnwrap(toolbar.layer)
        CATransaction.flush()
        let image = NSImage(size: content.bounds.size)
        do {
            image.lockFocus()
            defer { image.unlockFocus() }
            NSColor(srgbRed: 0.118, green: 0.122, blue: 0.133, alpha: 1).setFill()
            content.bounds.fill()
            imageForPage?.draw(in: page.frame)
            let context = try XCTUnwrap(NSGraphicsContext.current?.cgContext)
            context.saveGState()
            context.translateBy(x: toolbar.frame.minX, y: toolbar.frame.minY)
            chrome.render(in: context)
            context.restoreGState()
        }
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name))
    }
}

private enum DesktopFixtureError: LocalizedError {
    case timeout(String)
    case navigation(String)

    var errorDescription: String? {
        switch self {
        case .timeout(let operation): "Timed out while \(operation)."
        case .navigation(let detail): "Fixture navigation failed. \(detail)"
        }
    }
}
