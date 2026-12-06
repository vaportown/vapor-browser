import AppKit
import Network
import WebKit
import XCTest
@testable import VaporBrowserUI

final class DesktopBrowserWindowTests: XCTestCase {
    @MainActor
    func testAddressNavigationAndRecovery() throws {
        NSApplication.shared.finishLaunching()
        let server = try DesktopPageFixture()
        defer { server.stop() }
        try waitUntil("starting the loopback listener") { server.port != nil }
        let port = try XCTUnwrap(server.port)
        let start = "http://localhost:\(port)/start"
        let restored = "http://localhost:\(port)/recovered"

        let controller = DesktopBrowserWindowController(dataStore: .nonPersistent(), offscreen: true)
        defer { controller.window.close() }
        controller.show()
        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(controller.window.canBecomeKey)
        XCTAssertFalse(controller.window.canBecomeMain)
        XCTAssertLessThan(controller.window.frame.maxX, 0)
        XCTAssertTrue(controller.addressField.isEditable)
        XCTAssertEqual(controller.addressField.stringValue, "")
        XCTAssertFalse(controller.webView.configuration.websiteDataStore.isPersistent)
        try capture(controller, named: "01-address-on-launch.png")

        controller.addressField.stringValue = start
        controller.submitAddress()
        try waitForPage("Fixture", controller: controller)
        XCTAssertEqual(controller.addressField.stringValue, start)
        XCTAssertFalse(controller.webView.isHidden)
        try capture(controller, named: "02-page-open.png")

        controller.window.setContentSize(controller.window.contentMinSize)
        controller.addressField.stringValue = "file:///private/unsupported"
        controller.submitAddress()
        XCTAssertEqual(controller.webView.url?.absoluteString, start)
        XCTAssertEqual(controller.statusLabel.stringValue, "Enter a valid HTTP or HTTPS address.")
        XCTAssertFalse(controller.statusLabel.isHidden)
        controller.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        try waitUntil("restoring the committed address") { controller.addressField.stringValue == start }
        XCTAssertFalse(controller.statusLabel.isHidden, "Returning focus to the rendered page keeps the error visible.")
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.toolbar.hasAmbiguousLayout)
        try capture(controller, named: "03-unsupported-address.png")

        XCTAssertTrue(controller.open(try XCTUnwrap(URL(string: restored))))
        try waitForPage("Recovered", controller: controller)
        XCTAssertEqual(controller.addressField.stringValue, restored)
        XCTAssertTrue(controller.statusLabel.isHidden)
        XCTAssertFalse(controller.webView.isHidden)
        try capture(controller, named: "04-recovered.png")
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
    private func waitForPage(_ title: String, controller: DesktopBrowserWindowController) throws {
        try waitUntil("loading \(title), url=\(controller.webView.url?.absoluteString ?? "nil")", timeout: 5) {
            (!controller.webView.isLoading && controller.webView.title == title) ||
                !controller.statusLabel.isHidden
        }
        if controller.webView.title != title {
            throw DesktopFixtureError.navigation(controller.statusLabel.stringValue)
        }
    }

    @MainActor
    private func waitUntil(_ operation: @autoclosure () -> String, timeout: TimeInterval = 3, _ ready: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !ready() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        if !ready() { throw DesktopFixtureError.timeout(operation()) }
    }

    @MainActor
    private func capture(_ controller: DesktopBrowserWindowController, named name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["RA_WALK_DIR"] else { return }
        let content = try XCTUnwrap(controller.window.contentView)
        content.layoutSubtreeIfNeeded()
        let toolbar = controller.toolbar
        let page = controller.webView
        var pageSnapshot: Result<NSImage, Error>?
        if page.url != nil, !page.isHidden {
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = false
            page.takeSnapshot(with: configuration) { image, error in
                if let image { pageSnapshot = .success(image) }
                else { pageSnapshot = .failure(error ?? DesktopFixtureError.timeout("capturing \(name)")) }
            }
            try waitUntil("capturing \(name)") { pageSnapshot != nil }
        }
        let imageForPage = try pageSnapshot?.get()
        content.displayIfNeeded()
        let chrome = try XCTUnwrap(toolbar.layer)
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

/// Serves only the two synthetic pages from an ephemeral loopback port.
private final class DesktopPageFixture {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "vapor.desktop-page-fixture")

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let queue = self.queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.receive(on: connection)
        }
        listener.start(queue: queue)
    }

    var port: UInt16? { listener.port?.rawValue }

    func stop() { listener.cancel() }

    private static func receive(on connection: NWConnection, request: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { content, _, complete, error in
            var request = request
            if let content { request.append(content) }
            guard request.count < 16_384, error == nil else {
                connection.cancel()
                return
            }
            let line = String(decoding: request, as: UTF8.self)
            guard line.contains("\r\n\r\n") else {
                if complete { connection.cancel() }
                else { receive(on: connection, request: request) }
                return
            }
            let recovered = line.hasPrefix("GET /recovered ")
            let title = recovered ? "Recovered" : "Fixture"
            let heading = recovered ? "You’re back online" : "Vapor Browser fixture"
            let body = """
                <!doctype html><meta charset="utf-8"><title>\(title)</title>
                <style>body{margin:34px;background:#f6f4ee;color:#222;font:16px -apple-system}h1{font-size:26px}</style>
                <h1>\(heading)</h1><p>Local page for the standalone browser journey.</p>
                """
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
