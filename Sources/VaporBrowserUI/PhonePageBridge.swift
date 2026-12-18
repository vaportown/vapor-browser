// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import VaporTabLink
import WebKit

/// WebKit treats evaluating script from native code as a user gesture. Instead,
/// an isolated document script waits for a reply. Polls never activate the page.
/// A tab owns one bridge, with at most one unanswered request in either direction.
/// spec[impl view.remote.input-confined]
@MainActor
package final class PhonePageBridge: NSObject, WKScriptMessageHandlerWithReply {
    private let world = WKContentWorld.world(name: "town.vapor.browser.iphone")
    private let name = "vaporPhonePage"
    private weak var view: WKWebView?
    private var generation: UUID?
    var onReplacement: (() -> Void)?

    func documentID(in sender: WKWebView) -> UUID? { sender === view ? generation : nil }

    private func replace(_ sender: WKWebView?) {
        view = sender
        generation = sender == nil ? nil : UUID()
        onReplacement?()
    }

    let channel = PhoneDocumentChannel()

    package override init() { super.init() }

    @available(macOS 26, *)
    package func install(in controller: WKUserContentController) {
        controller.addScriptMessageHandler(self, contentWorld: world, name: name)
        controller.addUserScript(WKUserScript(source: PhoneWebPage.script, injectionTime: .atDocumentEnd,
                                               forMainFrameOnly: true, in: world))
    }

    package func uninstall(from controller: WKUserContentController) {
        controller.removeScriptMessageHandler(forName: name, contentWorld: world)
        replace(nil)
        channel.disconnect()
    }

    package func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == "https",
              let sender = message.webView, let body = message.body as? [String: String],
              let id = body["id"], let value = body["value"], value.utf8.count <= 256
        else { replyHandler(nil, nil); return }

        if id.isEmpty && value == "ready" {
            replace(sender)
            channel.connected(replyHandler)
            return
        }
        guard sender === view else { replyHandler(nil, nil); return }
        channel.receive(id: id, value: value, replyHandler: replyHandler)
    }

    #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
    func beginInteraction(_ sender: WKWebView, key: String, origin: String,
                          validate: () throws -> Void) async throws -> Bool {
        try await channel.beginInteraction(key: key, origin: origin) {
            try validate()
            guard sender === view else { throw TabLinkError.unavailable }
        }
    }
    #endif

    func begin(_ sender: WKWebView, key: String, origin: String, localWatch: Bool = false,
               validate: () throws -> Void) async throws -> Bool {
        try await channel.begin(key: key, origin: origin, localWatch: localWatch) {
            try validate()
            guard sender === view else { throw TabLinkError.unavailable }
        }
    }
}

@MainActor
final class PhoneDocumentChannel {
    typealias Reply = @MainActor @Sendable (Any?, String?) -> Void
    private var next: Reply?
    private var session: String?
    private var request: UUID?
    private var answer: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?
    static let inputLifetime: TimeInterval = 0.75
    private var inputDispatched = false
    private enum Mode: String {
        case phone = "begin", watch = "watch"
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        case interactive = "interact"
        #endif
    }
    private var mode = Mode.watch
    private var release: (() -> Void)?

    func connected(_ reply: @escaping Reply) {
        disconnect()
        next = reply
    }

    func disconnect() {
        session = nil
        timeout?.cancel()
        timeout = nil
        request = nil
        answer?.resume(throwing: TabLinkError.unavailable)
        answer = nil
        let reply = next
        next = nil
        reply?(nil, nil)
        settled()
    }

    func receive(id: String, value: String, replyHandler: @escaping Reply) {
        guard request?.uuidString == id, next == nil else { replyHandler(nil, nil); return }
        timeout?.cancel()
        timeout = nil
        request = nil
        next = replyHandler
        // Local takeover may have cancelled the request while WebKit was working.
        if session == nil && value != "stopped" {
            send(["op": "stop"])
        } else {
            answer?.resume(returning: value)
            answer = nil
        }
        settled()
    }

    private func send(_ message: [String: Any]) {
        guard let reply = next else { return }
        next = nil
        let id = UUID()
        request = id
        var body = message
        body["id"] = id.uuidString
        let isInput = message["op"] as? String == "apply"
        if isInput { inputDispatched = true }
        let deadline = ContinuousClock.now.advanced(by: .seconds(isInput ? Self.inputLifetime : 2))
        timeout = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.expire(id)
        }
        reply(body, nil)
    }

    func expire(_ id: UUID) {
        guard request == id else { return }
        // Keep the request ID only to recognize a late receipt. That receipt
        // can retire the observer, never return input to an expired session.
        timeout?.cancel()
        timeout = nil
        session = nil
        answer?.resume(throwing: TabLinkError.unavailable)
        answer = nil
        settled()
    }

    // Stop refuses new input immediately. A dispatched action can already be in
    // WebKit's queue. Keep native controls suspended until it answers or expires.
    func afterInput(_ finish: @escaping () -> Void) {
        if inputDispatched { release = finish } else { finish() }
    }

    private func settled() {
        inputDispatched = false
        let finish = release
        release = nil
        finish?()
    }

    func begin(key: String, origin: String, localWatch: Bool = false, validate: () throws -> Void) async throws -> Bool {
        try await open(key: key, origin: origin, mode: localWatch ? .watch : .phone, validate: validate)
    }

    #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
    func beginInteraction(key: String, origin: String, validate: () throws -> Void) async throws -> Bool {
        try await open(key: key, origin: origin, mode: .interactive, validate: validate)
    }
    #endif

    private func open(key: String, origin: String, mode: Mode, validate: () throws -> Void) async throws -> Bool {
        // The document-end message or a preceding stop can be one IPC turn behind the load.
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while session == nil && next == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try validate()
        guard session == nil, next != nil else { throw TabLinkError.unavailable }
        session = key
        self.mode = mode
        return try await dispatch(mode.rawValue, key: key, arguments: ["origin": origin]) == "ok"
    }

    func call(_ operation: String, key: String, arguments: [String: Any] = [:]) async throws -> String {
        guard mode == .phone || operation == "stamp" else { throw TabLinkError.unauthorized }
        return try await dispatch(operation, key: key, arguments: arguments)
    }

    #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
    /// An interactive page also refuses generic calls. Only these two
    /// checked, fixed-point cases may consume its current document stamp.
    func act(_ action: TabInteractionAction, key: String, expected: String,
             by deadline: ContinuousClock.Instant) async throws {
        let now = ContinuousClock.now
        guard mode == .interactive, key == session, expected.hasPrefix(key + "/"), deadline > now,
              deadline <= now + .milliseconds(750) else { throw TabLinkError.unauthorized }
        let duration = (deadline - now).components
        let ms = duration.attoseconds / 1_000_000_000_000_000
        guard ms > 0 else { throw TabLinkError.expired }
        let expiry = Date().timeIntervalSince1970 * 1000 + Double(ms)
        var arguments: [String: Any] = ["expected": expected, "expiry": expiry]
        switch action {
        case .tap(let x, let y):
            guard x < 10_000, y < 10_000 else { throw TabLinkError.invalid }
            arguments["x"] = Double(x) / 10_000
            arguments["y"] = Double(y) / 10_000
            arguments["scroll"] = 0.0
        case .scroll(let step):
            guard (-1000...1000).contains(step), step != 0 else { throw TabLinkError.invalid }
            arguments["x"] = 0.0
            arguments["y"] = 0.0
            arguments["scroll"] = Double(step) / 1000
        }
        guard .now < deadline, try await dispatch("apply", key: key, arguments: arguments) == "ok",
              key == session, .now < deadline else { throw TabLinkError.expired }
    }
    #endif

    private func dispatch(_ operation: String, key: String, arguments: [String: Any]) async throws -> String {
        try Task.checkCancellation()
        guard key == session, next != nil, request == nil else { throw TabLinkError.unavailable }
        var body = arguments
        body["op"] = operation
        body["session"] = key
        return try await withCheckedThrowingContinuation { continuation in
            answer = continuation
            send(body)
        }
    }

    func stop(_ key: String) {
        guard session == key else { return }
        session = nil
        answer?.resume(throwing: TabLinkError.expired)
        answer = nil
        if next != nil { send(["op": "stop"]) }
    }
}
#endif
