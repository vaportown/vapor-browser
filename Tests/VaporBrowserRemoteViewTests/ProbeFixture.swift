#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import Network
import WebKit
import XCTest
@testable import VaporBrowserRemoteView

/// The test process behaves like the browser daemon: an app that never activates.
@MainActor
enum ProbeApplication {
    private static let launched: Void = {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
    }()
    static func start() { _ = launched }

    /// Cases whose failure would show a menu or panel on this screen, or switch on secure
    /// keyboard input for every app, run only in CI, never at a Mac where a person works.
    static var allowsHostWideEffects: Bool { ProcessInfo.processInfo.environment["CI"] == "true" }
}

/// Serves the bundled probe from one loopback port. Two servers make two origins.
final class ProbeServer: @unchecked Sendable {
    let listener: NWListener
    let root: URL
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "probe-server")

    init(root: URL) throws {
        self.root = root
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
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [root] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let name = String(path.split(separator: "?").first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let file = root.appendingPathComponent(name.isEmpty ? "probe.html" : name)
            let body = name.contains("..") ? nil : try? Data(contentsOf: file)
            let type = file.pathExtension == "js" ? "text/javascript" : "text/html; charset=utf-8"
            var head = body == nil ? "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n"
                : "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body!.count)\r\n"
            head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + (body ?? Data()), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

enum ProbeVisibility: String {
    /// Option 3: the tab window is never ordered in, as agent tabs are today.
    case hidden
    /// Option 2: ordered in at a position off every display, with WebKit's occlusion detection off.
    case offscreen
    /// Option 2 without the private switch: ordered in off every display, occlusion detection on.
    case offscreenOccludable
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
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Self.store
        configuration.mediaTypesRequiringUserActionForPlayback = []
        if installsViewScript { RemoteViewPageScript.install(into: configuration, handler: nativeUI) }
        webView = RemoteViewWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        injector = RemoteViewInjector(webView: webView)
        source = SnapshotFrameSource(webView: webView, scale: scale)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = nativeUI
        window.contentView = webView
        if visibility != .hidden {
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

    init() throws {
        let root = try XCTUnwrap(Bundle.module.url(forResource: "ViewProbe", withExtension: nil))
        main = try ProbeServer(root: root)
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

/// What the host's person would notice: the active app, the key window, and the clipboard.
@MainActor
struct HostFocus: Equatable {
    let keyWindow: ObjectIdentifier?
    let appActive: Bool
    let pasteboardChangeCount: Int

    static func now() -> HostFocus {
        HostFocus(keyWindow: NSApp.keyWindow.map(ObjectIdentifier.init), appActive: NSApp.isActive,
                  pasteboardChangeCount: NSPasteboard.general.changeCount)
    }

    /// The frontmost app is never this process. Another app may come forward because the
    /// person switched apps; that is not a failure of injection.
    static var thisProcessIsFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }
}

/// Reads the probe's 16-cell marker from a frame.
enum ProbeMarker {
    static func decode(_ frame: RemoteViewFrame) -> Int? {
        let buffer = frame.pixelBuffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let scale = frame.pixelSize.width / frame.pointSize.width
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var value = 0
        for cell in 0..<16 {
            let x = Int((CGFloat(cell) * 8 + 4) * scale), y = Int(4 * scale)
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
