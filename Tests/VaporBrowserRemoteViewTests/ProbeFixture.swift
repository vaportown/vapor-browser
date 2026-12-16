// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import Network
import WebKit
import XCTest
@testable import VaporBrowserRemoteView

/// Where the web-view tests may run. Every case that opens a web view, overrides the key
/// window, focuses a password field, or injects input runs only on GitHub's hosted runners
/// for this repository: the workflow sets `VAPOR_VIEW_HOST_TESTS=1`, GitHub Actions sets
/// `GITHUB_ACTIONS`, and its hosted runners set `RUNNER_ENVIRONMENT=github-hosted`. `CI` is
/// not the switch, since many local tools set it.
enum ProbeHost {
    static func enabled(in environment: [String: String]) -> Bool {
        environment["VAPOR_VIEW_HOST_TESTS"] == "1" && environment["GITHUB_ACTIONS"] == "true"
            && environment["RUNNER_ENVIRONMENT"] == "github-hosted"
    }

    static var enabled: Bool { enabled(in: ProcessInfo.processInfo.environment) }

    /// The measurement job sets `VAPOR_VIEW_MEASURE=1` as well.
    static var measures: Bool { enabled && ProcessInfo.processInfo.environment["VAPOR_VIEW_MEASURE"] == "1" }

    static let skipReason = "web-view tests run only on GitHub hosted runners (VAPOR_VIEW_HOST_TESTS=1 from the workflow, "
        + "GITHUB_ACTIONS=true, RUNNER_ENVIRONMENT=github-hosted): they open web views, override the key window, "
        + "focus password fields, and inject input"
}

/// A test case that opens web views: skipped with a printed reason outside CI.
class ProbeTestCase: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        guard ProbeHost.enabled else {
            print("Skipping \(name): \(ProbeHost.skipReason)")
            throw XCTSkip(ProbeHost.skipReason)
        }
    }
}

/// The test process behaves like the browser daemon: an accessory app with a main menu.
/// The menu's items carry the key equivalents an injected key must never reach; each
/// records its firing instead of acting.
@MainActor
enum ProbeApplication {
    final class Sentinel: NSObject {
        private(set) var fired: [String] = []
        @objc func fire(_ sender: NSMenuItem) { fired.append(sender.title) }
        func reset() { fired.removeAll() }
    }

    static let sentinel = Sentinel()
    static let sentinelKeys: [(String, String, NSEvent.ModifierFlags)] = [
        ("Quit", "q", .command), ("Close", "w", .command), ("Find", "f", .command), ("Settings", ",", .command),
        ("Hide", "h", .command), ("Use Selection for Find", "e", .command), ("Service", "l", [.command, .shift]),
    ]

    private static let launched: Void = {
        // Created as the guard's subclass when this is the first use of the shared application.
        _ = RemoteViewApplication.shared
        precondition(RemoteViewKeyResendGuard.install(), "the key resend guard could not be installed")
        NSApp.setActivationPolicy(.accessory)
        let menu = NSMenu(title: "Main")
        let appItem = NSMenuItem(title: "App", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "App")
        for (title, key, modifiers) in sentinelKeys {
            let item = NSMenuItem(title: title, action: #selector(Sentinel.fire(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = sentinel
            submenu.addItem(item)
        }
        appItem.submenu = submenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        NSApp.finishLaunching()
    }()
    static func start() { _ = launched }
}

/// Serves the bundled probe from one loopback port. Two servers make two origins.
final class ProbeServer: @unchecked Sendable {
    let listener: NWListener
    let root: URL
    /// Files served by name from outside the bundle, such as a video made by the test.
    let extra: [String: URL]
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "probe-server")

    init(root: URL, extra: [String: URL] = [:]) throws {
        self.root = root
        self.extra = extra
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws {
        let ready = AsyncStream<Result<UInt16, Error>> { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: continuation.yield(.success(listener.port?.rawValue ?? 0)); continuation.finish()
                case .failed(let error): continuation.yield(.failure(error)); continuation.finish()
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.start(queue: queue)
        for await result in ready { port = try result.get() }
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [root, extra] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let name = String(path.split(separator: "?").first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let file = extra[name] ?? root.appendingPathComponent(name.isEmpty ? "probe.html" : name)
            let body = name.contains("..") ? nil : try? Data(contentsOf: file)
            let type = switch file.pathExtension {
            case "js": "text/javascript"
            case "mp4": "video/mp4"
            default: "text/html; charset=utf-8"
            }
            var head: String, payload = Data()
            if let body {
                // Media loads ask for byte ranges.
                let range = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("range: bytes=") }
                    .map { $0.dropFirst("range: bytes=".count).split(separator: "-", omittingEmptySubsequences: false) }
                if let range, let start = Int(range.first ?? ""), start < body.count {
                    let end = min(Int(range.count > 1 ? range[1] : "") ?? body.count - 1, body.count - 1)
                    payload = body.subdata(in: start..<(end + 1))
                    head = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes \(start)-\(end)/\(body.count)\r\n"
                } else {
                    payload = body
                    head = "HTTP/1.1 200 OK\r\n"
                }
                head += "Content-Type: \(type)\r\nAccept-Ranges: bytes\r\nContent-Length: \(payload.count)\r\n"
            } else {
                head = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n"
            }
            head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

enum ProbeVisibility: String, CaseIterable {
    /// B1: the tab window is never ordered in, as agent tabs are today.
    case hidden
    /// A: ordered in at a position off every display, with WebKit's private occlusion switch off.
    case offscreen
    /// Ordered in off every display, occlusion detection on.
    case offscreenOccludable
    /// B3: a transparent, click-through window with one column of points on the main display.
    case invisibleOnScreen
    /// B4: hidden, with `WKPreferences.inactiveSchedulingPolicy` set to `none`.
    case hiddenInactivePolicyNone
}

/// One viewed probe tab: the host window, the web view, the injector, and the snapshot source.
@MainActor
final class ProbeTab: NSObject, WKNavigationDelegate {
    let window: RemoteViewHostWindow
    let webView: RemoteViewWebView
    let nativeUI = RemoteViewNativeUI()
    let injector: RemoteViewInjector
    let source: SnapshotFrameSource
    let visibility: ProbeVisibility
    private(set) var occlusionDetectionOff = false
    /// One non-persistent store for every probe tab in the process, so tabs share one
    /// network process. It never touches disk.
    static let store = WKWebsiteDataStore.nonPersistent()
    private var loaded: CheckedContinuation<Void, Error>?

    init(size: CGSize, visibility: ProbeVisibility, scale: CGFloat = 2, installsViewScript: Bool = true,
         presentsAsKey: Bool = true) {
        ProbeApplication.start()
        self.visibility = visibility
        window = RemoteViewHostWindow(contentRect: NSRect(x: -12000, y: -12000, width: size.width, height: size.height),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.presentsAsKey = presentsAsKey
        let configuration = Self.configuration()
        if visibility == .hiddenInactivePolicyNone { configuration.preferences.inactiveSchedulingPolicy = .none }
        if installsViewScript { RemoteViewPageScript.install(into: configuration, handler: nativeUI) }
        webView = RemoteViewWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        injector = RemoteViewInjector(webView: webView)
        source = SnapshotFrameSource(webView: webView, scale: scale)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = nativeUI
        window.contentView = webView
        nativeUI.injector = injector
        if visibility == .invisibleOnScreen, let screen = NSScreen.main {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.sharingType = .none
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            window.setFrameOrigin(NSPoint(x: screen.frame.maxX - 1, y: screen.frame.minY))
            window.orderFrontRegardless()
        } else if visibility == .offscreen || visibility == .offscreenOccludable {
            // WebKit's private switch, as its own test tools use it; test code only.
            let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if visibility == .offscreen, webView.responds(to: selector) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(webView.method(for: selector), to: Setter.self)(webView, selector, false)
                occlusionDetectionOff = true
            }
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
            window.orderBack(nil)
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        }
        window.makeFirstResponder(webView)
    }

    /// Every probe web view's configuration: the shared non-persistent store.
    static func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.mediaTypesRequiringUserActionForPlayback = []
        return configuration
    }

    /// Whether the off-display position is off every attached display.
    var isOffEveryDisplay: Bool { !NSScreen.screens.contains { $0.frame.intersects(window.frame) } }

    func load(_ servers: ProbeServers, page: String = "probe.html") async throws {
        let url = URL(string: "http://127.0.0.1:\(servers.main.port)/\(page)?framePort=\(servers.frame.port)")!
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.load(URLRequest(url: url))
        }
    }

    /// Resize the window and the web view, starting a new geometry epoch.
    func resize(to size: CGSize) {
        window.setContentSize(size)
        injector.resize(to: size)
    }

    func close() {
        window.presentsAsKey = false
        webView.stopLoading()
        window.orderOut(nil)
        window.close()
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { loaded?.resume(); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loaded?.resume(throwing: error); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loaded?.resume(throwing: error); loaded = nil }
    }

    @discardableResult
    func js(_ script: String) async throws -> Any? {
        try await webView.evaluateJavaScript(script)
    }

    func seq() async throws -> Int { try await js("probe.seq()") as? Int ?? -1 }

    func log() async throws -> [[String: Any]] { try await js("probe.log()") as? [[String: Any]] ?? [] }

    /// A point in view coordinates at the centre of an element.
    func center(of id: String) async throws -> CGPoint {
        let value = try await js("probe.rect('\(id)')")
        let rect = try XCTUnwrap(value as? [Double])
        return CGPoint(x: rect[0] + rect[2] / 2, y: rect[1] + rect[3] / 2)
    }

    func rect(of id: String) async throws -> CGRect {
        let value = try await js("probe.rect('\(id)')")
        let rect = try XCTUnwrap(value as? [Double])
        return CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
    }

    func click(_ id: String, button: Int = 0, modifiers: RemoteViewModifiers = [], count: Int = 1) async throws {
        let point = try await center(of: id)
        let epoch = injector.geometry.current.epoch
        for click in 1...count {
            injector.send(.pointer(x: point.x, y: point.y, button: button, modifiers: modifiers, phase: .down, clickCount: click, epoch: epoch))
            injector.send(.pointer(x: point.x, y: point.y, button: button, modifiers: modifiers, phase: .up, clickCount: click, epoch: epoch))
        }
    }

    /// Wait for a condition, letting WebKit's messages run.
    func until(_ timeout: TimeInterval = 3, _ condition: () async throws -> Bool) async rethrows -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try await condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return try await condition()
    }
}

/// The main origin and the second origin for the cross-origin frame.
final class ProbeServers: @unchecked Sendable {
    let main: ProbeServer
    let frame: ProbeServer

    init(extra: [String: URL] = [:]) throws {
        let root = try XCTUnwrap(Bundle.module.url(forResource: "ViewProbe", withExtension: nil))
        main = try ProbeServer(root: root, extra: extra)
        frame = try ProbeServer(root: root)
    }

    func start() async throws {
        try await main.start()
        try await frame.start()
    }

    func stop() {
        main.stop()
        frame.stop()
    }
}

/// What the host's person would notice: the frontmost app, this process's key window and
/// active state, the general and find pasteboards, and the sentinel menu items.
@MainActor
struct HostFocus: Equatable {
    let frontmost: String?
    let keyWindow: ObjectIdentifier?
    let appActive: Bool
    let pasteboardChangeCount: Int
    let findPasteboardChangeCount: Int
    let menuActions: [String]

    static func now() -> HostFocus {
        let front = NSWorkspace.shared.frontmostApplication
        return HostFocus(frontmost: front.map { $0.bundleIdentifier ?? "pid \($0.processIdentifier)" },
                         keyWindow: NSApp.keyWindow.map(ObjectIdentifier.init), appActive: NSApp.isActive,
                         pasteboardChangeCount: NSPasteboard.general.changeCount,
                         findPasteboardChangeCount: NSPasteboard(name: .find).changeCount,
                         menuActions: ProbeApplication.sentinel.fired)
    }

    static var thisProcessIsFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }
}

/// Reads the probe's 16-cell marker from a frame.
enum ProbeMarker {
    static func decode(_ frame: RemoteViewFrame) -> Int? {
        decode(frame.pixelBuffer, points: frame.pointSize)
    }

    static func decode(_ buffer: CVPixelBuffer, points: CGSize) -> Int? {
        guard points.width >= 128, points.height >= 8,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let scale = CGFloat(CVPixelBufferGetWidth(buffer)) / points.width
        let y = Int(4 * scale)
        guard scale > 0, y < CVPixelBufferGetHeight(buffer) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var value = 0
        for cell in 0..<16 {
            let x = Int((CGFloat(cell) * 8 + 4) * scale)
            guard x < CVPixelBufferGetWidth(buffer) else { return nil }
            let offset = y * row + x * 4
            let luminance = (Int(base[offset]) + Int(base[offset + 1]) + Int(base[offset + 2])) / 3
            value = value << 1 | (luminance < 128 ? 1 : 0)
        }
        return value
    }

    /// The mean colour of the middle of a rectangle given in view points, as (r, g, b).
    static func color(in frame: RemoteViewFrame, rect: CGRect) -> (Int, Int, Int) {
        let buffer = frame.pixelBuffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let scale = frame.pixelSize.width / frame.pointSize.width
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var sums = (0, 0, 0), count = 0
        let inner = rect.insetBy(dx: rect.width * 0.3, dy: rect.height * 0.3)
        for y in stride(from: Int(inner.minY * scale), to: Int(inner.maxY * scale), by: 2) {
            for x in stride(from: Int(inner.minX * scale), to: Int(inner.maxX * scale), by: 2) {
                let offset = y * row + x * 4
                sums.0 += Int(base[offset + 2]); sums.1 += Int(base[offset + 1]); sums.2 += Int(base[offset])
                count += 1
            }
        }
        guard count > 0 else { return (-1, -1, -1) }
        return (sums.0 / count, sums.1 / count, sums.2 / count)
    }
}
#endif
