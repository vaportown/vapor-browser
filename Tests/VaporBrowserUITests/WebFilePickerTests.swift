// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import WebKit
import XCTest
@testable import VaporBrowserUI

final class WebFilePickerTests: XCTestCase {
    @MainActor
    func testUnfocusableParentAndConcurrentRequestsAreDeclined() {
        NativeTestApplication.start()
        let controller = DesktopBrowserWindowController(dataStore: .nonPersistent(), offscreen: true)
        controller.window.animationBehavior = .none
        controller.show()
        defer {
            controller.filePicker.cancel()
            controller.window.close()
        }
        XCTAssertTrue(controller.window.isVisible)
        XCTAssertFalse(controller.window.canBecomeKey)
        let options = WebFilePicker.Options(
            origin: "https://upload.example.invalid", allowsMultipleSelection: false, allowsDirectories: false
        )
        var denied: [[URL]?] = []
        controller.filePicker.choose(in: controller.window, options: options) { denied.append($0) }
        XCTAssertEqual(denied, [nil])
        XCTAssertNil(controller.window.attachedSheet)

        let presenter = TestFilePresenter()
        let picker = WebFilePicker(canPresent: { _ in true }, present: presenter.present)
        defer { picker.cancel() }
        var first: [[URL]?] = []
        var second: [[URL]?] = []
        picker.choose(in: controller.window, options: options) { first.append($0) }
        picker.choose(in: controller.window, options: options) { second.append($0) }
        XCTAssertTrue(first.isEmpty)
        XCTAssertEqual(second, [nil])
        XCTAssertEqual(presenter.responses.count, 1)
        presenter.responses.first?(nil)
        XCTAssertEqual(first, [nil])
    }

    @MainActor
    func testCancelThenAttachAndRevokeOnNavigation() async throws {
        NativeTestApplication.start()
        let uploadURL = try XCTUnwrap(URL(string: "https://upload.example.invalid/"))
        let nextURL = try XCTUnwrap(URL(string: "https://next.example.invalid/"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = directory.appendingPathComponent("note.txt")
        let contents = "Hello from the Vapor fixture."
        try contents.write(to: fixture, atomically: true, encoding: .utf8)

        let controller = DesktopBrowserWindowController(dataStore: .nonPersistent(), offscreen: true) { webView, request in
            guard request.url == uploadURL || request.url == nextURL else {
                XCTFail("Expected a synthetic fixture URL only.")
                return nil
            }
            return webView.loadSimulatedRequest(request, responseHTML: Self.fixturePage)
        }
        let presenter = TestFilePresenter()
        controller.filePicker = WebFilePicker(canPresent: { _ in true }, present: presenter.present)
        controller.window.animationBehavior = .none
        defer {
            controller.filePicker.cancel()
            controller.window.close()
        }
        controller.show()
        XCTAssertFalse(controller.window.canBecomeKey)
        XCTAssertTrue(controller.open(uploadURL))
        let page = controller.webView
        try await waitUntil("loading the file upload page", timeout: Self.pageLoad) { page.url == uploadURL && page.title == "Upload fixture" }

        _ = try await step("clicking the file field") {
            try await page.evaluateJavaScript("document.querySelector('input').click(); true")
        }
        try await waitUntil("opening the file picker") { presenter.responses.count == 1 }
        XCTAssertEqual(presenter.options.first?.origin, "https://upload.example.invalid")
        XCTAssertEqual(presenter.options.first?.allowsMultipleSelection, false)
        XCTAssertEqual(presenter.options.first?.allowsDirectories, false)
        presenter.responses[0](nil)
        try await waitUntil("cancelling the file picker") { try await Self.status(of: page) == "Selection cancelled." }
        let filesAfterCancel = try await step("counting files after cancelling") {
            try await page.evaluateJavaScript("document.querySelector('input').files.length") as? Int
        }
        XCTAssertEqual(filesAfterCancel, 0)
        try await step("capturing the cancelled page") { try await capture(page, name: "08-upload-cancelled.png") }

        _ = try await step("clicking the file field again") {
            try await page.evaluateJavaScript("document.querySelector('input').click(); true")
        }
        try await waitUntil("reopening the file picker") { presenter.responses.count == 2 }
        presenter.responses[1]([fixture])
        try await waitUntil("reading the selected file from the form") {
            try await Self.status(of: page) == "note.txt: " + contents
        }
        try await step("capturing the attached file") { try await capture(page, name: "09-upload-attached.png") }

        _ = try await step("clicking the multiple-file field") {
            try await page.evaluateJavaScript("document.querySelector('input').multiple = true; document.querySelector('input').click(); true")
        }
        try await waitUntil("opening a multiple-file picker") { presenter.responses.count == 3 }
        XCTAssertEqual(presenter.options.last?.allowsMultipleSelection, true)
        XCTAssertTrue(controller.open(nextURL))
        try await waitUntil("revoking the picker during navigation") { presenter.dismissals == 1 && page.url == nextURL }
        presenter.responses[2]([fixture])
        // A cross-site load starts a new web content process: on a loaded 3-CPU runner it can
        // take over 2 s, so page loads get the same 5 s bound as the browser window tests.
        try await waitUntil("loading the new document", timeout: Self.pageLoad) { page.title == "Upload fixture" && !page.isLoading }
        let filesAfterNavigation = try await step("counting files after navigating") {
            try await page.evaluateJavaScript("document.querySelector('input').files.length") as? Int
        }
        XCTAssertEqual(filesAfterNavigation, 0)
    }

    /// The bound on a page load, as in `DesktopBrowserWindowTests.waitForPage`.
    private static let pageLoad: TimeInterval = 5

    @MainActor
    private func waitUntil(_ operation: String, timeout: TimeInterval = 2, _ condition: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if try await step(operation, condition) { return }
            try await step(operation + ", between polls") { try await Task.sleep(for: .milliseconds(10)) }
        } while Date() < deadline
        // XCTest can report an earlier Swift error it observed instead of the one a test
        // throws, so the step is recorded as a failure first.
        XCTFail("timed out: \(operation)")
        throw UploadFixtureError.timeout(operation)
    }

    /// Names the step an error escaped from, so a failure says which await threw.
    @MainActor
    private func step<T>(_ operation: String, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as UploadFixtureError {
            throw error
        } catch {
            throw UploadFixtureError.failed(operation, String(describing: error))
        }
    }

    @MainActor
    private static func status(of page: WKWebView) async throws -> String? {
        try await page.evaluateJavaScript("document.querySelector('output').textContent") as? String
    }

    @MainActor
    private func capture(_ page: WKWebView, name: String) async throws {
        guard let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        let image = try await page.takeSnapshot(configuration: configuration)
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent(name))
    }

    private static let fixturePage = """
        <!doctype html>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:">
        <link rel="icon" href="data:,">
        <title>Upload fixture</title>
        <style>
          body { margin: 34px; background: #f6f4ee; color: #222; font: 16px -apple-system; }
          h1 { font-size: 26px; }
          input { margin-top: 6px; }
          output { display: block; margin-top: 18px; font-family: monospace; }
        </style>
        <h1>Attach a file</h1>
        <form>
          <label>Attachment<br><input type="file" name="attachment"></label>
        </form>
        <output></output>
        <script>
          const field = document.querySelector('input');
          const output = document.querySelector('output');
          field.addEventListener('cancel', () => { output.textContent = 'Selection cancelled.'; });
          field.addEventListener('change', async () => {
            const file = new FormData(field.form).get('attachment');
            output.textContent = file.name + ': ' + await file.text();
          });
        </script>
        """
}

@MainActor
private final class TestFilePresenter {
    var options: [WebFilePicker.Options] = []
    var responses: [@MainActor ([URL]?) -> Void] = []
    var dismissals = 0

    func present(
        in window: NSWindow,
        options: WebFilePicker.Options,
        completion: @escaping @MainActor ([URL]?) -> Void
    ) -> @MainActor () -> Void {
        self.options.append(options)
        responses.append(completion)
        return { self.dismissals += 1 }
    }
}

private enum UploadFixtureError: Error {
    case timeout(String)
    case failed(String, String)
}
