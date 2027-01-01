// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import CryptoKit
import Foundation
import VaporBrowserCore
import VaporBrowserUI
import WebKit

let lostSubmitReply = "Browser lost the reply. The page may have sent the text. Check the page before retrying."

/// Errors raised by the live macOS `WKWebView` engine.
public enum WebKitEngineError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case navigationTimedOut(String)
    case screenshotEncodingFailed
    case invalidSnapshotPayload(String)
    case jsActionFailed(String)
    case noOpenTabs
    case navigationFailed(String)
    case tabCapReached(maxTabs: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Invalid URL: '\(url)'"
        case .navigationFailed(let reason):
            return "Navigation failed: \(reason)"
        case .navigationTimedOut(let url):
            return "Navigation timed out while loading '\(url)'"
        case .invalidSnapshotPayload(let detail):
            return "Invalid snapshot payload from WebKit: \(detail)"
        case .jsActionFailed(let detail):
            return "Browser action failed: \(detail)"
        case .screenshotEncodingFailed:
            return "Failed to encode WebKit snapshot image as PNG."
        case .noOpenTabs:
            return "No open browser tabs available."
        case .tabCapReached(let maxTabs):
            return "Tab limit reached (\(maxTabs)); all open tabs are currently visible or busy. Close a tab or increase --max-tabs."
        }
    }
}

/// Per-tab WebKit navigation and UI delegate that coordinates async load completion
/// and auto-dismisses JavaScript dialogs so background tabs never hang.
@MainActor
final class TabNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    let filePicker = WebFilePicker()
    var phoneHeld = false
    var allowsPhoneNavigation: ((URL?) -> Bool)?
    var phoneLoading: ((Bool) -> Void)?
    var endPhoneSession: (() -> Void)?
    private let waiters = NavigationWaiters()
    private var loadTracker = NavigationLoadTracker()
    /// Retains the active `WKNavigation` while `.loading` so `libmalloc` cannot reuse its address
    /// for a subsequent navigation (`ObjectIdentifier` ABA).
    private var retainedNavigation: WKNavigation?
    private var currentTargetDescription: String?
    var isLoading: Bool { loadTracker.isLoading }
    var onDiagnostic: ((DiagnosticEntry) -> Void)?
    var onDocumentLeaving: (() -> Void)?
    /// Called when the main frame starts loading another document, or its process ends.
    var onMainFrameNavigationStart: (() -> Void)?
    private(set) var mainFrameStop: CapabilityHTTPStop? {
        didSet { reportedMainFrameStop = false }
    }
    private(set) var reportedMainFrameStop = false

    func checkMainFrameResponse() throws {
        if let mainFrameStop {
            reportedMainFrameStop = true
            throw mainFrameStop
        }
    }
    weak var passkeyFrames: PasskeyFrames?
    var onPageCommit: ((WKWebView) -> Void)?
    var onPageFinish: ((WKWebView) -> Void)?
    var onURLChange: ((URL?) -> Void)?
    /// The exact URL of a load the agent asked for (`open`, `navigate`). The main-frame navigation
    /// to that URL is exempt from `WebNavigationPolicy`, so the agent may still open `file:` or
    /// `data:` URLs; a redirect or a page-started navigation elsewhere is not.
    private var pendingAgentURL: URL?
    /// Whether the main frame committed a document since the current load began. A load that
    /// times out after committing has a usable page; one that never committed has nothing.
    var didCommitSinceLoadBegan: Bool { loadTracker.didCommitSinceLoadBegan }

    func beginNavigation() {
        filePicker.cancel()
        waiters.finish(.failure(CancellationError()))
        pendingAgentURL = nil
        retainedNavigation = nil
        currentTargetDescription = nil
        loadTracker.begin(expectsNonBlankTarget: false)
    }

    /// Marks the main-frame navigation to exactly `url` as requested by the agent, not the page.
    func beginAgentNavigation(to url: URL) {
        waiters.finish(.failure(CancellationError()))
        pendingAgentURL = url
        retainedNavigation = nil
        currentTargetDescription = url.absoluteString
        loadTracker.begin(expectsNonBlankTarget: !NavigationLoadTracker.isBlankOrEmpty(url))
    }

    func bindNavigation(_ navigation: WKNavigation?, missingNavigationError: Error?) {
        if loadTracker.isLoading, let navigation {
            retainedNavigation = navigation
        }
        let navID = navigation.map(ObjectIdentifier.init)
        if let immediate = loadTracker.bind(navigationID: navID, missingNavigationError: missingNavigationError) {
            pendingAgentURL = nil
            retainedNavigation = nil
            waiters.finish(immediate)
        }
    }

    private func isPendingAgentNavigation(_ url: URL?) -> Bool {
        guard let pending = pendingAgentURL, let url else { return false }
        return WebNavigationPolicy.isSameNavigationTarget(requested: pending, seen: url)
    }

    func waitForLoad(urlDescription: String, timeoutSeconds: Double = 20.0) async throws {
        switch loadTracker.phase {
        case .idle:
            return
        case .settled(let result):
            try result.get()
            return
        case .loading:
            break
        }
        try await waiters.wait(timeout: .seconds(timeoutSeconds)) { [weak self] in
            let error = WebKitEngineError.navigationTimedOut(urlDescription)
            self?.loadTracker.forceSettle(.failure(error))
            self?.pendingAgentURL = nil
            self?.retainedNavigation = nil
            return error
        }
    }

    func cancelAll(error: Error) {
        loadTracker.forceSettle(.failure(error))
        pendingAgentURL = nil
        retainedNavigation = nil
        waiters.finish(.failure(error))
    }

    // A second entry list can be a page read or a replacement submission.
    // Keep values out of the bridge. If WebKit omits the body, decline the veto.
    private func matchesForm(_ digest: String, method: String, query: String, request: URLRequest) -> Bool {
        guard query.utf8.count <= 65_536 else { return false }
        var bytes = Data(query.utf8)
        if method == "POST" {
            guard let body = request.httpBody, body.count <= 65_536 else { return false }
            bytes.append(0x0a)
            bytes.append(body)
        }
        return Data(SHA256.hash(data: bytes)).base64EncodedString() == digest
    }

    // Only a native submission requested by type can have a matching veto. Ask the
    // target frame in the isolated world. A sibling may send the same URL and body.
    fileprivate var typingSubmissions = Set<String>()

    private func allowUnlessChanged(
        _ action: WKNavigationAction, in webView: WKWebView,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard !typingSubmissions.isEmpty, action.navigationType == .formSubmitted,
              action.sourceFrame.isMainFrame, let frame = action.targetFrame,
              let method = action.request.httpMethod, method == "GET" || method == "POST",
              let url = action.request.url, var route = URLComponents(url: url, resolvingAgainstBaseURL: false),
              route.scheme == "http" || route.scheme == "https" else {
            decisionHandler(.allow)
            return
        }
        // Only the destination goes to the isolated frame.
        let query = route.percentEncodedQuery ?? ""
        route.user = nil
        route.password = nil
        route.query = nil
        route.fragment = nil
        guard let destination = route.string else {
            decisionHandler(.allow)
            return
        }
        let active = Array(typingSubmissions)
        // The frame can stop responding before it runs the script. Resolve each
        // policy decision once on the main actor, even if a late reply arrives.
        var pending: (@MainActor (WKNavigationActionPolicy) -> Void)? = decisionHandler
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard let decide = pending else { return }
            pending = nil
            decide(.allow)
        }
        Task { @MainActor [weak self] in
            let answer = try? await webView.callAsyncJavaScript(
                "return globalThis.__vaporFormVeto?.claim(active, method, destination)",
                arguments: ["active": active, "method": method, "destination": destination],
                in: frame, contentWorld: .defaultClient
            )
            guard let decide = pending else { return }
            pending = nil
            deadline.cancel()
            var ticket = answer as? String
            if let match = answer as? [String: String], let digest = match["digest"],
               self?.matchesForm(digest, method: method, query: query, request: action.request) == true {
                ticket = match["id"]
            }
            guard let id = ticket, active.contains(id), self?.typingSubmissions.contains(id) == true else {
                decide(.allow)
                return
            }
            decide(.cancel)
            // A lost acknowledgment leaves the caller with the uncertain-send warning.
            _ = try? await webView.callAsyncJavaScript(
                "globalThis.__vaporFormVeto?.stopped(id)",
                arguments: ["id": id], in: frame, contentWorld: .defaultClient
            )
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if phoneHeld, navigationAction.targetFrame?.isMainFrame != true || navigationAction.shouldPerformDownload {
            decisionHandler(.cancel)
            endPhoneSession?()
            return
        }
        if phoneHeld, allowsPhoneNavigation?(navigationAction.request.url) != true {
            decisionHandler(.cancel)
            return
        }
        // Subframes and new windows (handled in `createWebViewWith`) are not this tab's main frame.
        guard navigationAction.targetFrame?.isMainFrame == true else {
            allowUnlessChanged(navigationAction, in: webView, decisionHandler: decisionHandler)
            return
        }
        let url = navigationAction.request.url
        if navigationAction.navigationType == .other, isPendingAgentNavigation(url) {
            pendingAgentURL = nil
            decisionHandler(.allow)
            return
        }
        // History entries only exist for navigations that were allowed when they happened, so
        // back/forward (including a page's `history.back()`) and reload may revisit them.
        if navigationAction.navigationType == .backForward || navigationAction.navigationType == .reload {
            decisionHandler(.allow)
            return
        }
        if WebNavigationPolicy.allowsPageInitiatedNavigation(to: url) {
            if NavigationLoadTracker.isBlankOrEmpty(url) {
                loadTracker.allowBlankNavigation()
            }
            allowUnlessChanged(navigationAction, in: webView, decisionHandler: decisionHandler)
            return
        }
        recordBlockedNavigation(url: url, webView: webView, kind: "navigation")
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        filePicker.cancel()
        mainFrameStop = nil
        phoneLoading?(true)
        passkeyFrames?.reset()
        onMainFrameNavigationStart?()
        onDocumentLeaving?()
        if loadTracker.didStartProvisionalNavigation(navigationID: navigation.map(ObjectIdentifier.init)) {
            retainedNavigation = navigation
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse {
            mainFrameStop = CapabilityHTTPStop(
                status: http.statusCode, retryAfterMs: CapabilityHTTPStop.delay(http.value(forHTTPHeaderField: "Retry-After"))
            )
        }
        if !phoneHeld, response.canShowMIMEType { passkeyFrames?.observe(response) }
        guard phoneHeld else { decisionHandler(response.canShowMIMEType ? .allow : .cancel); return }
        guard response.isForMainFrame, response.canShowMIMEType,
              ["text/html", "application/xhtml+xml"].contains(response.response.mimeType?.lowercased() ?? ""),
              allowsPhoneNavigation?(response.response.url) == true
        else {
            decisionHandler(.cancel)
            endPhoneSession?()
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        if phoneHeld, allowsPhoneNavigation?(webView.url) != true { webView.stopLoading() }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        filePicker.cancel()
        let wasLoading = loadTracker.isLoading
        passkeyFrames?.commit()
        let matched = loadTracker.didCommit(
            navigationID: navigation.map(ObjectIdentifier.init),
            currentURL: webView.url
        )
        if matched || !wasLoading {
            onPageCommit?(webView)
            onURLChange?(webView.url)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        phoneLoading?(false)
        let wasLoading = loadTracker.isLoading
        let targetDesc = currentTargetDescription ?? "target URL"
        let fallbackError = WebKitEngineError.navigationFailed(
            "Navigation to '\(targetDesc)' ended on about:blank without loading target document"
        )
        let disposition = loadTracker.didFinish(
            navigationID: navigation.map(ObjectIdentifier.init),
            currentURL: webView.url,
            blankFallbackError: fallbackError
        )
        switch disposition {
        case .ignored:
            if !wasLoading {
                onPageFinish?(webView)
                onURLChange?(webView.url)
            }
        case .succeeded:
            onPageFinish?(webView)
            onURLChange?(webView.url)
            pendingAgentURL = nil
            retainedNavigation = nil
            waiters.finish(.success(()))
        case .failedBlankFallback:
            pendingAgentURL = nil
            retainedNavigation = nil
            waiters.finish(.failure(fallbackError))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        endPhoneSession?()
        let nsErr = error as NSError
        let isCancelled = nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
        let wrapped = WebKitEngineError.navigationFailed(error.localizedDescription)
        if loadTracker.didFail(
            navigationID: navigation.map(ObjectIdentifier.init),
            isCancelled: isCancelled,
            error: wrapped
        ) {
            pendingAgentURL = nil
            retainedNavigation = nil
            waiters.finish(.failure(wrapped))
        }
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        endPhoneSession?()
        let nsErr = error as NSError
        let isCancelled = nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
        let wrapped = WebKitEngineError.navigationFailed(error.localizedDescription)
        if loadTracker.didFail(
            navigationID: navigation.map(ObjectIdentifier.init),
            isCancelled: isCancelled,
            error: wrapped
        ) {
            pendingAgentURL = nil
            retainedNavigation = nil
            waiters.finish(.failure(wrapped))
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        endPhoneSession?()
        filePicker.cancel()
        passkeyFrames?.reset()
        onMainFrameNavigationStart?()
        onDocumentLeaving?()
        let wrapped = WebKitEngineError.navigationFailed("WebKit content process terminated.")
        loadTracker.forceSettle(.failure(wrapped))
        pendingAgentURL = nil
        retainedNavigation = nil
        waiters.finish(.failure(wrapped))
    }

    // MARK: - WKUIDelegate

    // spec[impl view.browser.native-ui-suppressed]
    private func allowsPrompt(in webView: WKWebView) -> Bool {
        if phoneHeld { endPhoneSession?(); return false }
        return webView.window?.isKeyWindow == true && webView.window?.isVisible == true
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        allowsPrompt(in: webView) ? .prompt : .deny
    }

    #if compiler(>=6.4)
    @available(macOS 27, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision {
        allowsPrompt(in: webView) ? .prompt : .deny
    }
    #endif

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if phoneHeld, challenge.protectionSpace.authenticationMethod != NSURLAuthenticationMethodServerTrust {
            endPhoneSession?()
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.performDefaultHandling, nil)
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        guard !phoneHeld else { completionHandler(nil); endPhoneSession?(); return }
        filePicker.choose(for: webView, parameters: parameters, frame: frame, completion: completionHandler)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard !phoneHeld else { endPhoneSession?(); return nil }
        // Keep target="_blank" navigations inside the same tab so agent refs remain in one handle.
        // Only http(s): a page must not be able to point the agent's tab at `file:` or `data:`.
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            if WebNavigationPolicy.allowsPopup(to: url) {
                webView.load(URLRequest(url: url))
            } else {
                recordBlockedNavigation(url: url, webView: webView, kind: "popup")
            }
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        recordDialog(kind: "alert", message: message, frame: frame, webView: webView)
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        recordDialog(kind: "confirm", message: message, frame: frame, webView: webView)
        completionHandler(false)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (String?) -> Void
    ) {
        recordDialog(kind: "prompt", message: prompt, frame: frame, webView: webView)
        completionHandler(nil)
    }

    private func recordBlockedNavigation(url: URL?, webView: WKWebView, kind: String) {
        // Name the URL WebKit saw (shortened: a data: URL can be megabytes).
        var seen = url?.absoluteString ?? "(no URL)"
        if seen.count > 200 { seen = String(seen.prefix(200)) + "…" }
        let entry = DiagnosticEntry(
            timestampMs: UInt64(Date().timeIntervalSince1970 * 1000),
            kind: .pageError,
            message: "Blocked page \(kind) to \(seen); pages may only navigate to http(s).",
            url: webView.url?.absoluteString
        )
        onDiagnostic?(entry)
    }

    private func recordDialog(kind: String, message: String, frame: WKFrameInfo, webView: WKWebView) {
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
        let url = frame.request.url?.absoluteString ?? webView.url?.absoluteString
        let entry = DiagnosticEntry(
            timestampMs: nowMs,
            kind: .dialog,
            message: "\(kind): \(message)",
            url: url
        )
        onDiagnostic?(entry)
    }
}

/// Weakly-scoped `WKScriptMessageHandler` forwarding passive page diagnostics from
/// `window.webkit.messageHandlers.vaporDiag` into a tab's `TabDiagnosticBuffer` without retain cycles.
@MainActor
private final class TabDiagnosticsMessageHandler: NSObject, WKScriptMessageHandler {
    static let handlerName = "vaporDiag"
    weak var owner: TabHandle?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard owner?.phoneHeld != true, message.name == Self.handlerName,
              let dict = message.body as? [String: Any],
              let kindRaw = dict["kind"] as? String,
              let kind = DiagnosticKind(rawValue: kindRaw),
              let msg = dict["message"] as? String
        else {
            return
        }
        let url = dict["url"] as? String
        let status: Int? = (dict["status"] as? NSNumber)?.intValue
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
        let entry = DiagnosticEntry(
            timestampMs: nowMs,
            kind: kind,
            message: msg,
            url: url,
            status: status
        )
        owner?.diagnostics.append(entry)
        if kind == .webauthnBlocked {
            owner?.footerView.showWebAuthnBlockedNotice()
        }
    }
}

/// Hook allowing `WebKitNetworkTap` to install its `.atDocumentStart` script and handler on every tab.
@MainActor
protocol TabNetworkTapAttachment: AnyObject {
    func bind(owner: TabHandle)
    func uninstall(from controller: WKUserContentController)
}

/// Live WebKit tab container pairing a `WKWebView` with an offscreen/hidden `NSWindow`.
@MainActor
final class TabHandle {
    static var makeNetworkTap: (@MainActor (WKUserContentController) -> (any TabNetworkTapAttachment))?
    let tabId: String
    let profile: String
    private let backingWindow: NSWindow
    var window: NSWindow { webView.window ?? backingWindow }
    weak var workspace: BrowserWorkspace?
    private(set) var workspaceTab: BrowserWorkspace.Tab?
    var inTabBar: Bool { workspaceTab?.workspace != nil }
    var onCloseTab: (() -> Void)?
    let webView: WKWebView
    let footerView: HandoffFooterView
    let delegate: TabNavigationDelegate
    var diagnostics = TabDiagnosticBuffer(capacity: 100)
    var networkTapExchanges: [NetworkTapExchange] = []
    var networkTapNextSequence: UInt64 = 1
    let networkTapReaders = NSHashTable<CapabilityPageTraffic>(options: [.weakMemory, .objectPointerPersonality])
    lazy var ephemeralCapturePacing = EphemeralCapturePacing()
    private var networkTapAttachment: (any TabNetworkTapAttachment)?
    var lastActiveAtMs: UInt64
    var inFlightCount: Int = 0
    var passiveWaiters = 0
    var phoneHeld = false {
        didSet {
            guard phoneHeld else { return }
            committedVisit = nil
            committedDocumentURL = nil
            CookieObservations.shared.leave(profile: profile, tabID: tabId)
        }
    }
    var onWindowHidden: (() -> Void)?
    /// Set when the window is handed to a person; cleared when it is hidden.
    let workflowPrompt = WorkflowPrompt()
    var workflowActive = false {
        didSet { updateLocalNavigationAccess() }
    }
    var workflowCancelled = false
    var handoffPresented = false
    /// How the latest handoff was put in front of the person, or why it waits.
    var presentation: PresentationOutcome?
    let historySession: HistorySession?
    var requestID: String?
    var previousReceipt: DurableHandoffReceipt?
    let sessionPage = SessionBrowserPage()
    private var committedVisit: (id: String, url: URL, at: Date, write: Task<Void, Never>)?

    // The linked CLI process attaches session labels after the open reply.
    // Let it see the committed visit even on an instant cache hit.
    func waitForHistoryCommit() async {
        await committedVisit?.write.value
    }
    private var committedDocumentURL: URL?
    private var locationObserver: NSKeyValueObservation?
    private let diagnosticsHandler: TabDiagnosticsMessageHandler
    let handoffSession: HandoffSession
    #if compiler(>=6.2)
    let phoneDocument = PhonePageBridge()
    #endif
    let passkeyBridge: PasskeyBridge
    /// Set for an ephemeral tab: its passkeys live in memory and go with the tab.
    private let ephemeralPasskeys: InMemoryPasskeyStore?

    init(tabId: String, profile: String, dataStore: WKWebsiteDataStore, lastActiveAtMs: UInt64,
         agentSessionID: String?, reason: String?, passkeyStore: any PasskeyStore) {
        historySession = dataStore.isPersistent ? HistorySession(
            id: UUID().uuidString, profile: profile, source: .agent, tabID: tabId,
            agentSessionID: agentSessionID, reason: reason
        ) : nil
        self.tabId = tabId
        self.profile = profile
        self.lastActiveAtMs = lastActiveAtMs

        let rect = NSRect(x: 0, y: 0, width: 1280, height: 860 + Int(HandoffFooterView.minimumHeight))
        let window = HandoffWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Vapor Browser — \(profile) [\(tabId)]"
        window.isReleasedWhenClosed = false
        window.center()

        let userContentController = WKUserContentController()
        let diagScript = WKUserScript(
            source: diagnosticsUserScriptJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        userContentController.addUserScript(diagScript)

        // A page's first capture listener can hide a submit from listeners added at typing time.
        // Install before page scripts, in the same isolated world as typeRefJS.
        userContentController.addUserScript(WKUserScript(
            source: """
            (() => {
              const guards = globalThis.__vaporFormGuards = new Set();
              const check = event => {
                if (event.type === 'submit' || event.isTrusted) {
                  for (const guard of guards) guard(event);
                }
              };
              window.addEventListener('submit', check, true);
              window.addEventListener('formdata', check, true);
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        ))

        let diagHandler = TabDiagnosticsMessageHandler()
        userContentController.add(diagHandler, name: TabDiagnosticsMessageHandler.handlerName)
        let tapAttachment = Self.makeNetworkTap?(userContentController)

        // Vapor Browser is the page's passkey provider. Persistent profiles keep passkeys in the
        // login keychain; an ephemeral tab keeps them in memory until it closes.
        let ephemeralPasskeys = dataStore.isPersistent ? nil : InMemoryPasskeyStore()
        let passkeyBridge = PasskeyBridge(
            profile: profile, store: ephemeralPasskeys ?? passkeyStore, presence: WindowPasskeyPresence(window: window)
        )
        passkeyBridge.phonePasskeys = WindowPhonePasskeys(window: window)
        passkeyBridge.install(in: userContentController)
        #if compiler(>=6.2)
        if #available(macOS 26, *), dataStore.isPersistent {
            phoneDocument.install(in: userContentController)
        }
        #endif

        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.userContentController = userContentController
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.applicationNameForUserAgent = BrowserUserAgent.applicationName()

        let webView = WKWebView(frame: rect, configuration: config)

        let delegate = TabNavigationDelegate()
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate

        let footerView = installHandoffContentView(
            in: window,
            webView: webView,
            profile: dataStore.isPersistent ? BrowserWorkspace.Profile.named(profile).displayName
                                            : BrowserWorkspace.Profile.temporary.displayName,
            initialMessage: HandoffDefaults.showMessage
        )

        self.backingWindow = window
        self.webView = webView
        self.footerView = footerView
        self.delegate = delegate
        self.diagnosticsHandler = diagHandler
        self.passkeyBridge = passkeyBridge
        self.ephemeralPasskeys = ephemeralPasskeys
        self.handoffSession = HandoffSession(window: window, footer: footerView) { [weak webView] status in
            HandoffResult(status: status, tabId: tabId,
                          url: webView?.url?.absoluteString ?? "", title: webView?.title ?? "")
        }

        diagHandler.owner = self
        self.networkTapAttachment = tapAttachment
        tapAttachment?.bind(owner: self)
        delegate.onDiagnostic = { [weak self] entry in
            guard self?.phoneHeld != true else { return }
            self?.diagnostics.append(entry)
        }
        passkeyBridge.handoffFooter = footerView
        passkeyBridge.onEvent = { event in logStderr("\(event.summary) [\(profile) \(tabId)]") }
        passkeyBridge.onNotice = { [weak self] notice in
            guard let self, !self.delegate.phoneHeld else { return }
            self.diagnostics.append(DiagnosticEntry(
                timestampMs: UInt64(Date().timeIntervalSince1970 * 1000), kind: .webauthnBlocked,
                message: "Passkey request not served: \(notice.rawValue)", url: self.webView.url?.absoluteString
            ))
            self.footerView.showWebAuthnBlockedNotice(notice)
        }
        delegate.passkeyFrames = passkeyBridge.frames
        delegate.onMainFrameNavigationStart = { [weak self, weak passkeyBridge] in
            passkeyBridge?.cancelAll()
            self?.footerView.clearWebAuthnNotice()
            self?.invalidateSessionPage()
            self?.networkTapExchanges.removeAll()
        }
        delegate.onURLChange = { [weak self] url in
            self?.observeSessionPage()
            self?.footerView.updateLocation(url: url)
        }
        handoffSession.connectNavigation(to: webView) { [weak self] in
            self?.lastActiveAtMs = WebKitEngine.nowMs()
        }
        if historySession != nil {
            CookieObservations.shared.track(store: dataStore, profile: profile)
            delegate.onDocumentLeaving = { CookieObservations.shared.leave(profile: profile, tabID: tabId) }
            delegate.onPageCommit = { [weak self] view in self?.recordCommit(view) }
            delegate.onPageFinish = { [weak self] view in self?.enrichVisit(view) }
        }
        // A site can change routes and request a passkey in one JavaScript turn. WebKit
        // delivers the URL change on the main thread before the next script message.
        // Cancel the previous route's requests here, before a new one can arrive.
        // spec[impl view.browser.delegated-sign-in]
        locationObserver = webView.observe(\.url, options: [.old, .new]) { [weak self] _, change in
            guard let self else { return }
            if let oldURL = change.oldValue ?? nil, let newURL = change.newValue ?? nil {
                MainActor.assumeIsolated {
                    self.passkeyBridge.pageURLChanged(from: oldURL, to: newURL, footer: self.footerView)
                }
            }
            // History API changes have no navigation-delegate commit. Record only the final visit.
            Task { @MainActor [weak self] in
                guard let self, self.historySession != nil else { return }
                self.observeSessionPage()
                guard let last = self.committedDocumentURL, let url = self.webView.url,
                      !self.webView.isLoading, url != last,
                      BrowserHistoryPrivacy.location(url) != BrowserHistoryPrivacy.location(last) else { return }
                self.recordCommit(self.webView)
                self.enrichVisit(self.webView)
            }
        }
        footerView.onOpenExternal = { [weak webView] in
            guard let url = webView?.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else {
                return
            }
            let workspace = NSWorkspace.shared
            // Select the target explicitly so a change of default browser cannot send
            // the blocked ceremony back to Vapor, including another installed copy.
            let preferred = workspace.urlForApplication(toOpen: url)
            let candidates = [preferred].compactMap { $0 } + workspace.urlsForApplications(toOpen: url)
            guard let browser = candidates.first(where: { candidate in
                guard let identifier = Bundle(url: candidate)?.bundleIdentifier else { return false }
                return identifier != "town.vapor.browser"
            }) else {
                NSLog("Vapor Browser could not find another browser for the security-key handoff.")
                return
            }
            workspace.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        }
        // A person pasted a link, such as a sign-in link from an email, into the footer.
        footerView.onOpenLink = { [weak self] url in
            guard let self else { return }
            self.lastActiveAtMs = UInt64(Date().timeIntervalSince1970 * 1000)
            self.webView.load(URLRequest(url: url))
            // Give the page the keyboard so the person can continue signing in.
            self.window.makeFirstResponder(self.webView)
        }
        handoffSession.onWindowHidden = { [weak self] in
            // A person can spend longer than the idle limit reviewing a
            // page. Give the agent the full interval after the window closes.
            self?.lastActiveAtMs = WebKitEngine.nowMs()
            self?.delegate.filePicker.cancel()
            self?.passkeyBridge.cancelAll()
            self?.cancelWorkflow()
            self?.handoffPresented = false
            self?.onWindowHidden?()
        }
    }

    /// Leave invisible automation tabs in their private, offscreen window.
    /// A background tab cannot answer a prompt on the selected tab's behalf.
    @discardableResult
    func mount(select: Bool = true) -> Bool {
        guard let workspace else { return true }
        if workspaceTab == nil {
            let tab = BrowserWorkspace.Tab(profile: historySession == nil ? .temporary : .named(profile),
                                           window: backingWindow, page: webView, handoff: handoffSession)
            tab.mayLeave = { [weak self] in
                guard let self else { return true }
                return !phoneHeld && !workflowActive && !handoffSession.isPickingElement
            }
            tab.didMove = { [weak self] parent in
                guard let self else { return }
                (passkeyBridge.presence as? WindowPasskeyPresence)?.window = parent
                (passkeyBridge.phonePasskeys as? WindowPhonePasskeys)?.window = parent
                lastActiveAtMs = WebKitEngine.nowMs()
            }
            tab.close = { [weak self] in
                guard let self, !phoneHeld else { return }
                if hasActiveHandoff || workflowActive { handoffSession.cancelAndHide() }
                else { onCloseTab?() }
            }
            workspaceTab = tab
        }
        guard let workspaceTab else { return false }
        return workspace.present(workspaceTab, select: select)
    }

    @discardableResult
    func focus() -> Bool {
        guard mount() else { return false }
        hiddenForQuit = false
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func updateTitle(_ title: String) { backingWindow.title = title }

    func updateLocalNavigationAccess() {
        // After Stop sharing, the person can navigate on the Mac while the agent waits.
        handoffSession.navigationSuspended = delegate.phoneHeld || workflowActive
    }

    private func recordCommit(_ view: WKWebView) {
        // Agent history is searchable even if there is no live tab handle.
        guard !phoneHeld else { return }
        committedVisit = nil
        committedDocumentURL = view.url
        guard let session = historySession else { return }
        CookieObservations.shared.leave(profile: profile, tabID: tabId)
        guard let url = view.url, BrowserHistoryPrivacy.location(url) != nil else { return }
        CookieObservations.shared.visit(profile: profile, tabID: tabId, sessionID: session.id, url: url)
        let id = UUID().uuidString
        let at = Date()
        // A commit precedes the new title. Only take title and metadata from the finished document.
        let write = Task {
            do { try await BrowserHistoryStore.shared.recordVisit(session: session, id: id, url: url, title: "", at: at) }
            catch { logStderr("Failed to record a browser history visit: " + error.localizedDescription) }
        }
        committedVisit = (id, url, at, write)
    }

    private func enrichVisit(_ view: WKWebView) {
        guard !phoneHeld, let session = historySession, let url = view.url, BrowserHistoryPrivacy.location(url) != nil else { return }
        // WKWebView may publish its final URL after didCommit. The matching didFinish
        // is still a committed document and must get an index entry.
        if committedVisit?.url != url { recordCommit(view) }
        guard let visit = committedVisit else { return }
        Task { [weak self] in
            guard self?.phoneHeld == false, self?.committedVisit?.id == visit.id,
                  let document = await HistoryPageMetadata.read(from: view, expectedURL: visit.url) else { return }
            await visit.write.value
            guard self?.phoneHeld == false, self?.committedVisit?.id == visit.id else { return }
            do { try await BrowserHistoryStore.shared.recordVisit(session: session, id: visit.id, url: visit.url,
                                                                  title: document.title, metadata: document.fields, at: visit.at) }
            catch { logStderr("Failed to update browser history metadata: " + error.localizedDescription); return }
            let icon = await HistorySiteIcon.capture(in: view, history: .shared, session: session, visitID: visit.id, url: visit.url) {
                self?.phoneHeld == false && self?.committedVisit?.id == visit.id
            }
            guard let self, !phoneHeld, committedVisit?.id == visit.id, view.url == visit.url else { return }
            if let icon { workspace?.recordProfileIcon(icon, for: profile, url: visit.url) }
            handoffSession.favicon = icon.map { (visit.url, $0) }
        }
    }

    /// A handoff that has not been finished or cancelled.
    var hasActiveHandoff: Bool {
        handoffPresented && handoffSession.isActive
    }

    /// Set when Quit hid this tab's window while it was minimized. Its Dock tile may linger, but
    /// the person put it away: it no longer protects the tab. Cleared when the window is shown.
    var hiddenForQuit = false

    /// Minimized by a person and not since put away with Quit.
    var isMinimizedByPerson: Bool {
        window.isMiniaturized && !hiddenForQuit
    }

    /// A person may be using this tab: never reap or evict it.
    var isHumanHeld: Bool {
        inTabBar || window.isVisible || isMinimizedByPerson || hasActiveHandoff
    }

    func waitForHandoff() async -> HandoffResult {
        await handoffSession.waitForCompletion()
    }

    func cancelWorkflow() {
        guard workflowActive else { return }
        workflowCancelled = true
        workflowPrompt.cancel()
    }

    func tearDown() {
        invalidateSessionPage()
        delegate.filePicker.cancel()
        cancelWorkflow()
        passkeyBridge.cancelAll()
        workflowPrompt.cancel()
        workspaceTab?.remove()
        handoffSession.tearDown()
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: TabDiagnosticsMessageHandler.handlerName
        )
        networkTapAttachment?.uninstall(from: webView.configuration.userContentController)
        networkTapAttachment = nil
        networkTapExchanges.removeAll()
        #if compiler(>=6.2)
        if #available(macOS 26, *), historySession != nil {
            phoneDocument.uninstall(from: webView.configuration.userContentController)
        }
        #endif
        passkeyBridge.uninstall(from: webView.configuration.userContentController)
        ephemeralPasskeys?.removeAll()
        delegate.onMainFrameNavigationStart = nil
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        delegate.onDiagnostic = nil
        locationObserver = nil
        if historySession != nil { CookieObservations.shared.leave(profile: profile, tabID: tabId) }
        delegate.onDocumentLeaving = nil
        delegate.onPageCommit = nil
        delegate.onPageFinish = nil
        delegate.onURLChange = nil
        onWindowHidden = nil
        diagnosticsHandler.owner = nil
    }
}

private struct JSActionResponse: Decodable {
    let ok: Bool
    let error: String?
    let ref: String?
    let tag: String?
    let submission: BrowserActionResult.Submission?
}

private final class EngineMonitorHolder: @unchecked Sendable {
    var reaperTask: Task<Void, Never>?
    var memoryPressureSource: DispatchSourceMemoryPressure?
    var logins: DispatchSourceFileSystemObject?

    func stop() {
        reaperTask?.cancel()
        reaperTask = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        logins?.cancel()
        logins = nil
    }

    deinit {
        stop()
    }
}

/// Real macOS `WKWebView` implementation of `BrowserEngine`.
///
/// - Uses `WKWebsiteDataStore(forIdentifier: StoreId.uuid(for: profile))` so every profile
///   has an isolated, persistent cookie & storage container matching `vapor-plugin-claude-reset`.
/// - Enforces all formal invariants (`ProfileIsolation`, `MonotonicSnapshotEpoch`,
///   `NoStaleRefAction`, `TabLifecycleConservation`) via `BrowserSessionLedger`.
/// - Keeps windows hidden/offscreen by default so agents never steal focus unless
///   `showWindow(tabId:visible:true)` is explicitly requested.
@MainActor
public final class WebKitEngine: SessionBrowserEngine {
    var hasVisibleDesktopWindow: (() -> Bool)?
    var keepDockIcon = false
    weak var workspace: BrowserWorkspace? {
        didSet {
            refreshProfiles()
            workspace?.reloadProfiles = { [weak self] in self?.refreshProfiles() }
            workspace?.newAgentTab = { [weak self] profile in
                Task { @MainActor in await self?.newWorkspaceTab(profile) }
            }
        }
    }

    private var profileNames: [String] {
        let saved = knownProfiles.union(profileIndex.load().map(\.name))
        return systemProfiles.visible(saved, open: Set(ledger.listTabs(profile: nil).map(\.profile)))
    }

    private func refreshProfiles() {
        guard let workspace else { return }
        if monitors.logins == nil {
            monitors.logins = systemProfiles.observe { [weak self] in
                guard let self, self.workspace?.visible == true else { return }
                self.refreshProfiles()
            }
        }
        let names = profileNames
        if workspace.profiles != names { workspace.profiles = names }
    }

    private func newWorkspaceTab(_ profile: BrowserWorkspace.Profile) async {
        guard let workspace, workspace.visible else { return }
        do {
            let info = try await openTab(url: "about:blank", profile: profile == .temporary ? nil : profile.name,
                                         ephemeral: profile == .temporary, keepOpenOnTimeout: false)
            var opened = false
            defer { if !opened { _ = try? closeTabSync(tabId: info.tabId) } }
            let tab = try requireTabHandle(tabId: info.tabId)
            guard workspace.visible, tab.mount() else { return }
            try tab.handoffSession.beginBrowsing(openLink: true)
            opened = true
        } catch {
            workspace.currentDesktop?.showNotice("Couldn’t open a tab. Close an unused tab and try again.", onSeen: {})
        }
    }

    private var ledger = BrowserSessionLedger(recordTrace: false)
    private(set) var tabs: [String: TabHandle] = [:]
    private(set) var tabOrder: [String] = []
    private var dataStores: [String: WKWebsiteDataStore] = [:]
    private var knownProfiles: Set<String> = [StoreId.defaultProfile]
    private let reaperPolicy: TabReaperPolicy
    let workflowLibrary = WorkflowLibrary()
    private let profileIndex: ProfileIndexStore
    private let systemProfiles = SystemProfiles()
    private let monitors = EngineMonitorHolder()
    /// Passkeys of persistent profiles, in the login keychain.
    let passkeyStore: any PasskeyStore = KeychainPasskeyStore()

    public init(
        reaperPolicy: TabReaperPolicy = TabReaperPolicy(),
        profileIndex: ProfileIndexStore = ProfileIndexStore(fileURL: ProfileIndexStore.defaultFileURL())
    ) {
        self.reaperPolicy = reaperPolicy
        self.profileIndex = profileIndex
        WebKitNetworkTap.installHook()
        // WebKit initializes its main RunLoop when the first API object is created.
        // `WKWebsiteDataStore.allDataStoreIdentifiers` resumes on that RunLoop, so with
        // zero tabs open, `profilesSummary()` would otherwise segfault the daemon.
        _ = WKWebViewConfiguration()
    }

    // MARK: - Background Lifecycle Monitors

    /// Starts the periodic idle tab reaper (ticks every 60s when `reaperPolicy.idleTTLMs > 0`).
    public func startReaper() {
        monitors.reaperTask?.cancel()
        monitors.reaperTask = nil

        guard reaperPolicy.idleTTLMs > 0 else { return }

        monitors.reaperTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { break }
                let victims = self.reaperPolicy.selectIdleTabsToReap(
                    tabs: self.currentActivitySnapshots(),
                    nowMs: Self.nowMs()
                )
                for tabId in victims {
                    guard let h = self.tabs[tabId], !h.isHumanHeld, h.inFlightCount == 0 else { continue }
                    logStderr("Reaping idle tab '\(tabId)' (idleTTLMs=\(self.reaperPolicy.idleTTLMs))")
                    _ = try? self.closeTabSync(tabId: tabId)
                }
            }
        }
    }

    /// Starts the macOS memory-pressure listener to reclaim hidden non-busy tabs under pressure.
    public func startMemoryPressureMonitor() {
        monitors.memoryPressureSource?.cancel()
        monitors.memoryPressureSource = nil

        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            let isCritical = source.data.contains(.critical)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let victims = self.reaperPolicy.selectMemoryPressureTabsToReap(
                    tabs: self.currentActivitySnapshots(),
                    nowMs: Self.nowMs(),
                    critical: isCritical
                )
                for tabId in victims {
                    guard let h = self.tabs[tabId], !h.isHumanHeld, h.inFlightCount == 0 else { continue }
                    logStderr("Reaping tab '\(tabId)' under \(isCritical ? "critical" : "warning") memory pressure")
                    _ = try? self.closeTabSync(tabId: tabId)
                }
            }
        }
        source.resume()
        monitors.memoryPressureSource = source
    }

    /// Cancels any active background reaper task and memory pressure monitor.
    public func stopBackgroundMonitors() {
        monitors.stop()
    }

    // MARK: - BrowserEngine

    public func listTabs(profile: String?) async throws -> [BrowserTabInfo] {
        let records = ledger.listTabs(profile: profile)
        return records.compactMap { record in
            if let handle = tabs[record.tabId] {
                guard !handle.phoneHeld else { return nil }
                let liveURL = handle.webView.url?.absoluteString
                let liveTitle = handle.webView.title
                return BrowserTabInfo(
                    tabId: record.tabId,
                    profile: record.profile,
                    url: (liveURL?.isEmpty == false) ? liveURL! : record.url,
                    title: (liveTitle?.isEmpty == false) ? liveTitle! : record.title,
                    epoch: record.epoch, sessionId: handle.historySession?.id
                )
            }
            return BrowserTabInfo(record: record)
        }
    }

    public func openTab(url rawURL: String, profile: String?) async throws -> BrowserTabInfo {
        try await openTab(url: rawURL, profile: profile, ephemeral: false)
    }

    public func openTab(url rawURL: String, profile: String?, ephemeral: Bool) async throws -> BrowserTabInfo {
        try await openTab(url: rawURL, profile: profile, ephemeral: ephemeral, keepOpenOnTimeout: false)
    }

    public func openTab(
        url rawURL: String,
        profile: String?,
        ephemeral: Bool,
        keepOpenOnTimeout: Bool
    ) async throws -> BrowserTabInfo {
        try await openTab(url: rawURL, profile: profile, ephemeral: ephemeral, keepOpenOnTimeout: keepOpenOnTimeout, agentSessionID: nil, reason: nil)
    }

    public func openTab(url rawURL: String, profile: String?, ephemeral: Bool, keepOpenOnTimeout: Bool,
                        agentSessionID: String?, reason: String?, link: BrowserSessionLink? = nil) async throws -> BrowserTabInfo {
        guard (agentSessionID?.utf8.count ?? 0) <= 256, (reason?.utf8.count ?? 0) <= 2048 else {
            throw WorkflowProblem("Session ID or reason is too long.")
        }
        // 1. Validate URL, mutual exclusivity, and profile name BEFORE evicting any tab.
        let targetURL = try normalizeURL(rawURL)
        let resolvedProfile: String?
        if ephemeral {
            if let profile, !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SessionError.invalidProfile(
                    "Cannot specify both 'profile' ('\(profile)') and 'ephemeral: true'; they are mutually exclusive."
                )
            }
            resolvedProfile = nil
        } else {
            do {
                resolvedProfile = try StoreId.normalizeProfile(profile)
            } catch let err as StoreIdError {
                throw SessionError.invalidProfile(err.localizedDescription)
            }
        }

        // 2. Enforce tab cap via synchronous LRU eviction (no suspension points before inserting new tab).
        while tabs.count >= reaperPolicy.maxTabs {
            guard let victimId = reaperPolicy.selectEvictionCandidate(tabs: currentActivitySnapshots()) else {
                throw WebKitEngineError.tabCapReached(maxTabs: reaperPolicy.maxTabs)
            }
            _ = try closeTabSync(tabId: victimId)
        }

        // 3. Create ledger record and WebKit data store.
        let now = Self.nowMs()
        let record: TabRecord
        let store: WKWebsiteDataStore
        if ephemeral {
            record = try ledger.openTab(profile: nil, url: targetURL.absoluteString, ephemeral: true)
            store = WKWebsiteDataStore.nonPersistent()
        } else {
            let normalizedProfile = resolvedProfile ?? StoreId.defaultProfile
            record = try ledger.openTab(profile: normalizedProfile, url: targetURL.absoluteString, ephemeral: false)
            knownProfiles.insert(record.profile)
            try? profileIndex.record(profile: record.profile, nowMs: now)
            store = dataStore(for: record.profile)
        }

        let handle = TabHandle(
            tabId: record.tabId,
            profile: record.profile,
            dataStore: store,
            lastActiveAtMs: now, agentSessionID: agentSessionID, reason: reason,
            passkeyStore: passkeyStore
        )
        handle.workspace = workspace
        if !ephemeral, workspace?.profiles.contains(record.profile) == false { refreshProfiles() }
        handle.onCloseTab = { [weak self, weak handle] in
            guard let self, let handle, tabs[handle.tabId] === handle else { return }
            _ = try? closeTabSync(tabId: handle.tabId)
        }
        handle.sessionPage.link = link
        handle.onWindowHidden = { [weak self] in
            self?.updateActivationPolicyIfNoWindowsVisible()
        }
        tabs[record.tabId] = handle
        tabOrder.append(record.tabId)

        return try await withActiveTab(handle) {
            var timeoutWarning: String?
            if targetURL.absoluteString != "about:blank" {
                handle.delegate.beginAgentNavigation(to: targetURL)
                let navigation = handle.webView.load(URLRequest(url: targetURL))
                handle.delegate.bindNavigation(
                    navigation,
                    missingNavigationError: WebKitEngineError.navigationFailed(
                        "WebKit did not start navigation to '\(targetURL.absoluteString)'"
                    )
                )
                do {
                    try await handle.delegate.waitForLoad(urlDescription: targetURL.absoluteString)
                } catch WebKitEngineError.navigationTimedOut(let description)
                    where keepOpenOnTimeout || handle.delegate.didCommitSinceLoadBegan
                {
                    // The page committed (it is usable, still loading subresources), or `login`
                    // shows the window either way. Keep the tab and say so.
                    let reason = handle.delegate.didCommitSinceLoadBegan
                        ? "the page loaded but was still loading resources after the timeout"
                        : "the page was still loading after the timeout; the window shows it as it finishes"
                    timeoutWarning = "Load of '\(description)' timed out: \(reason)."
                    logStderr("\(timeoutWarning ?? "") Keeping tab '\(record.tabId)'.")
                } catch {
                    // A tab whose first load failed is closed, so `tabs` never lists a dead tab.
                    _ = try? closeTabSync(tabId: record.tabId)
                    throw error
                }
            }

            if link != nil, timeoutWarning == nil { await handle.waitForHistoryCommit() }
            let finalURL = handle.webView.url?.absoluteString ?? record.url
            let finalTitle = handle.webView.title ?? record.title
            handle.updateTitle(makeWindowTitle(profile: record.profile, tabId: record.tabId, pageTitle: finalTitle))

            return BrowserTabInfo(
                tabId: record.tabId,
                profile: record.profile,
                url: finalURL.isEmpty ? record.url : finalURL,
                title: finalTitle,
                epoch: record.epoch,
                sessionId: handle.historySession?.id, warning: timeoutWarning
            )
        }
    }

    public func navigate(tabId: String, url rawURL: String) async throws -> BrowserTabInfo {
        let targetURL = try normalizeURL(rawURL)
        let handle = try requireTabHandle(tabId: tabId)
        let record = try ledger.navigate(tabId: tabId, url: targetURL.absoluteString)

        return try await withActiveTab(handle) {
            handle.delegate.beginAgentNavigation(to: targetURL)
            let navigation = handle.webView.load(URLRequest(url: targetURL))
            handle.delegate.bindNavigation(
                navigation,
                missingNavigationError: WebKitEngineError.navigationFailed(
                    "WebKit did not start navigation to '\(targetURL.absoluteString)'"
                )
            )
            try await handle.delegate.waitForLoad(urlDescription: targetURL.absoluteString)

            let finalURL = handle.webView.url?.absoluteString ?? record.url
            let finalTitle = handle.webView.title ?? record.title
            handle.updateTitle(makeWindowTitle(profile: record.profile, tabId: record.tabId, pageTitle: finalTitle))

            return BrowserTabInfo(
                tabId: record.tabId,
                profile: record.profile,
                url: finalURL.isEmpty ? record.url : finalURL,
                title: finalTitle,
                epoch: record.epoch, sessionId: handle.historySession?.id
            )
        }
    }

    public func snapshot(tabId: String) async throws -> PageSnapshot {
        try await snapshot(tabId: tabId, selector: nil, maxElements: nil)
    }

    public func snapshot(
        tabId: String,
        selector: String?,
        maxElements: Int?
    ) async throws -> PageSnapshot {
        let existing = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let script = snapshotExtractionJS(selector: selector, maxElements: maxElements ?? 150)
            let rawResult = try await handle.webView.callAsyncJavaScript(
                "return \(script)", arguments: [:], in: nil, contentWorld: .defaultClient
            )
            guard let jsonString = rawResult as? String else {
                throw WebKitEngineError.invalidSnapshotPayload("Expected JSON string from snapshotExtractionJS")
            }

            let payload: RawSnapshotPayload
            do {
                payload = try JSONDecoder().decode(RawSnapshotPayload.self, from: Data(jsonString.utf8))
            } catch {
                throw WebKitEngineError.invalidSnapshotPayload(error.localizedDescription)
            }

            let resolvedURL = payload.url.isEmpty ? (handle.webView.url?.absoluteString ?? existing.url) : payload.url
            let resolvedTitle = payload.title.isEmpty ? (handle.webView.title ?? existing.title) : payload.title

            let updated = try ledger.recordSnapshot(
                tabId: tabId,
                url: resolvedURL,
                title: resolvedTitle,
                refs: payload.elements.map(\.ref)
            )

            return PageSnapshot(
                tabId: updated.tabId,
                profile: updated.profile,
                url: updated.url,
                title: updated.title,
                epoch: updated.epoch,
                elements: payload.elements,
                textPreview: payload.textPreview,
                totalElementCount: payload.totalElementCount,
                diagnosticSummary: handle.diagnostics.summaryLine()
            )
        }
    }

    public func click(tabId: String, ref: String, epoch: UInt64) async throws -> BrowserActionResult {
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        let handle = try requireTabHandle(tabId: tabId)
        let canonicalRef = SnapshotRef.parse(ref) ?? ref

        return try await withActiveTab(handle) {
            let script = clickRefJS(ref: canonicalRef)
            let rawResult = try await handle.webView.evaluateJavaScript(script)
            try validateJSActionResult(rawResult, action: "click \(canonicalRef)")

            return BrowserActionResult(
                tabId: record.tabId,
                ref: canonicalRef,
                epoch: record.epoch,
                message: "Clicked \(canonicalRef) on \(record.tabId) at epoch \(record.epoch)"
            )
        }
    }

    public func clickXY(tabId: String, x: Double, y: Double) async throws -> String {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let script = clickXYJS(x: x, y: y)
            let rawResult = try await handle.webView.evaluateJavaScript(script)
            try validateJSActionResult(rawResult, action: "click at (\(x), \(y))")

            return "Clicked (\(x), \(y)) on \(tabId)"
        }
    }

    public func pointerClick(tabId: String, target: ClickTarget) async throws -> String {
        let handle = try requireTabHandle(tabId: tabId)
        guard handle.inFlightCount == 0, !handle.hasActiveHandoff, !handle.webView.isLoading else {
            throw WebKitEngineError.jsActionFailed("Choose an idle, loaded tab. Finish any active handoff first.")
        }
        let arguments: [String: Any]
        switch target {
        case let .element(ref, epoch):
            _ = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
            arguments = ["ref": SnapshotRef.parse(ref) ?? ref, "x": 0, "y": 0]
        case let .point(x, y):
            _ = try requireOpenRecord(tabId: tabId)
            arguments = ["ref": "", "x": x, "y": y]
        }
        return try await withActiveTab(handle) {
            try Task.checkCancellation()
            let result = try await handle.webView.callAsyncJavaScript(
                Self.pointerClickScript, arguments: arguments, in: nil, contentWorld: .defaultClient
            )
            try validateJSActionResult(result, action: "pointer click")
            return "Sent one pointer click on \(tabId). Check the page before continuing."
        }
    }

    public func type(
        tabId: String,
        ref: String,
        text: String,
        epoch: UInt64,
        submit: Bool
    ) async throws -> BrowserActionResult {
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        let handle = try requireTabHandle(tabId: tabId)
        let canonicalRef = SnapshotRef.parse(ref) ?? ref

        return try await withActiveTab(handle) {
            try Task.checkCancellation()
            let script = typeRefJS(ref: canonicalRef, text: text, submit: submit)
            let submissionID = submit ? UUID().uuidString : nil
            if let submissionID { handle.delegate.typingSubmissions.insert(submissionID) }
            defer {
                if let submissionID { handle.delegate.typingSubmissions.remove(submissionID) }
            }
            let rawResult: Any?
            do {
                rawResult = try await handle.webView.callAsyncJavaScript(
                    "return \(script)", arguments: submissionID.map { ["vaporSubmitID": $0] } ?? [:],
                    in: nil, contentWorld: .defaultClient
                )
            } catch where submit {
                // A navigation or interruption can lose the reply after a send.
                throw WebKitEngineError.jsActionFailed(lostSubmitReply)
            }
            let response = try validateJSActionResult(
                rawResult, action: "type into \(canonicalRef)", submitting: submit
            )
            let count = text.count
            let unit = count == 1 ? "character" : "characters"
            var message = "Typed \(count) \(unit) into \(canonicalRef) on \(record.tabId) at epoch \(record.epoch)."
            switch response.submission {
            case .submitted: message += " The form fired a submit event. Check the page for confirmation."
            case .handled: message += " The page handled Enter by canceling a key event. Check the page before retrying."
            case .blocked: message += " The form blocked submission. Check its fields."
            case .noForm: message += " Sent Enter. The field has no form of its own."
            case nil: break
            }

            return BrowserActionResult(
                tabId: record.tabId,
                ref: canonicalRef,
                epoch: record.epoch,
                message: message,
                submission: response.submission
            )
        }
    }

    public func eval(tabId: String, expression: String) async throws -> BrowserEvalResult {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let rawResult = try await handle.webView.evaluateJavaScript(expression)
            let value = Self.convertToJSONValue(rawResult)
            return BrowserEvalResult(tabId: tabId, value: value)
        }
    }

    public func screenshot(tabId: String, path: String?) async throws -> BrowserScreenshotResult {
        try await screenshot(tabId: tabId, path: path, annotate: false)
    }

    public func screenshot(
        tabId: String,
        path: String?,
        annotate: Bool
    ) async throws -> BrowserScreenshotResult {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let image: NSImage
            if annotate {
                _ = try await handle.webView.evaluateJavaScript(annotateOverlayJS)
                do {
                    let config = WKSnapshotConfiguration()
                    // Hidden tabs can suspend the page's animation clock.
                    // Ask WebKit to include the pending overlay in this capture.
                    config.afterScreenUpdates = true
                    image = try await handle.webView.takeSnapshot(configuration: config)
                } catch {
                    _ = try? await handle.webView.evaluateJavaScript(removeAnnotateOverlayJS)
                    throw error
                }
                _ = try? await handle.webView.evaluateJavaScript(removeAnnotateOverlayJS)
            } else {
                let config = WKSnapshotConfiguration()
                image = try await handle.webView.takeSnapshot(configuration: config)
            }

            guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let base64 = await ScreenshotEncoder.shared.base64PNG(pixels, pointSize: image.size)
            else {
                throw WebKitEngineError.screenshotEncodingFailed
            }

            // The daemon never writes files, whatever `path` says: a caller could otherwise write
            // anywhere this user can. Clients save the returned image themselves.
            return BrowserScreenshotResult(
                tabId: tabId,
                mimeType: "image/png",
                base64Data: base64,
                savedPath: nil
            )
        }
    }

    public func press(tabId: String, key: String) async throws -> String {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let script = pressKeyJS(key: key)
            let rawResult = try await handle.webView.evaluateJavaScript(script)
            try validateJSActionResult(rawResult, action: "press \(key)")

            return "Pressed \(key) on \(tabId)"
        }
    }

    public func wait(
        tabId: String,
        selector: String?,
        text: String?,
        timeoutSecs: Double
    ) async throws -> Bool {
        _ = try requireOpenRecord(tabId: tabId)
        let initialHandle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(initialHandle) {
            let clampedTimeout = min(max(timeoutSecs.isFinite ? timeoutSecs : 10.0, 0.1), 120.0)
            let condition = PageCondition(selector: selector, text: text)
            let deadline = ContinuousClock.now + .seconds(clampedTimeout)
            return try await condition.wait(in: initialHandle.webView, until: deadline) {
                _ = try requireOpenRecord(tabId: tabId)
                _ = try requireTabHandle(tabId: tabId)
            }
        }
    }

    public func back(tabId: String) async throws -> String {
        let record = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let didGoBack = handle.webView.canGoBack
            if didGoBack {
                handle.delegate.beginNavigation()
                let navigation = handle.webView.goBack()
                handle.delegate.bindNavigation(navigation, missingNavigationError: nil)
                try? await handle.delegate.waitForLoad(urlDescription: "back", timeoutSeconds: 10.0)
            }

            let currentURL = handle.webView.url?.absoluteString ?? record.url
            let resolvedURL = currentURL.isEmpty ? record.url : currentURL
            if didGoBack {
                _ = try ledger.navigate(tabId: tabId, url: resolvedURL)
            }
            let currentTitle = handle.webView.title ?? record.title
            handle.updateTitle(makeWindowTitle(profile: record.profile, tabId: record.tabId, pageTitle: currentTitle))
            return resolvedURL
        }
    }

    public func reload(tabId: String) async throws -> String {
        let record = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            handle.delegate.beginNavigation()
            let navigation = handle.webView.reload()
            handle.delegate.bindNavigation(navigation, missingNavigationError: nil)
            try? await handle.delegate.waitForLoad(urlDescription: record.url, timeoutSeconds: 15.0)

            let currentURL = handle.webView.url?.absoluteString ?? record.url
            let resolvedURL = currentURL.isEmpty ? record.url : currentURL
            _ = try ledger.navigate(tabId: tabId, url: resolvedURL)
            let currentTitle = handle.webView.title ?? record.title
            handle.updateTitle(makeWindowTitle(profile: record.profile, tabId: record.tabId, pageTitle: currentTitle))
            return resolvedURL
        }
    }

    public func logs(tabId: String, clear: Bool) async throws -> [DiagnosticEntry] {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let entries = handle.diagnostics.entries()
            if clear {
                handle.diagnostics.clear()
            }
            return entries
        }
    }

    private func closeTabSync(tabId: String) throws -> BrowserTabInfo {
        try tabs[tabId]?.requireLocalControl()
        let record = try ledger.closeTab(tabId: tabId)
        if let handle = tabs.removeValue(forKey: tabId) {
            tabOrder.removeAll { $0 == tabId }
            handle.delegate.cancelAll(error: SessionError.tabClosed(tabId: tabId))
            handle.webView.stopLoading()
            handle.tearDown()
            handle.window.orderOut(nil)
            handle.window.close()
            updateActivationPolicyIfNoWindowsVisible()
        }
        if SystemProfiles.isSystem(record.profile) { refreshProfiles() }
        return BrowserTabInfo(record: record)
    }

    public func closeTab(tabId: String) async throws -> BrowserTabInfo {
        try closeTabSync(tabId: tabId)
    }

    public func showWindow(tabId: String?, visible: Bool) async throws -> String {
        try await showWindow(tabId: tabId, visible: visible, message: nil)
    }

    public func showWindow(tabId: String?, visible: Bool, message: String?) async throws -> String {
        if let tabId {
            _ = try requireOpenRecord(tabId: tabId)
            let handle = try requireTabHandle(tabId: tabId)
            return try await withActiveTab(handle) {
                if visible {
                    let outcome = try await presentWindowAfterPresence(for: handle, message: message, resetDefaultIfNil: !handle.window.isVisible)
                    return outcome.message
                } else {
                    handle.handoffSession.cancelAndHide()
                    WindowPresenter.shared.forget(handle)
                    return "Hidden window for \(handle.tabId) (profile: \(handle.profile))"
                }
            }
        }

        if visible {
            let handle = try resolveTargetTabForShow(tabId: nil)
            return try await withActiveTab(handle) {
                let outcome = try await presentWindowAfterPresence(for: handle, message: message, resetDefaultIfNil: !handle.window.isVisible)
                return outcome.message
            }
        } else {
            let now = Self.nowMs()
            for handle in tabs.values { try handle.requireLocalControl() }
            for handle in tabs.values {
                handle.cancelWorkflow()
                handle.lastActiveAtMs = now
                handle.inFlightCount += 1
                handle.handoffSession.cancelAndHide()
                WindowPresenter.shared.forget(handle)
                handle.inFlightCount = max(0, handle.inFlightCount - 1)
            }
            updateActivationPolicyIfNoWindowsVisible()
            return "Hidden all browser windows"
        }
    }

    /// Whether a self-update may restart the daemon now: no window a person is using, no handoff,
    /// nothing in flight, and no tab used within `quietMs`.
    public func isIdleForUpdate(quietMs: UInt64) -> Bool {
        UpdateInstallGate.canInstallNow(tabs: currentActivitySnapshots(), nowMs: Self.nowMs(), quietMs: quietMs)
    }

    /// Open tabs, reported as `liveSessions` by `GET /v1/features`.
    public var openTabCount: Int { tabs.count }

    /// A person chose Quit: hide every handoff window (cancelling open handoffs) and keep serving.
    public func hideAllWindowsForQuit() {
        for handle in tabs.values where handle.inTabBar || handle.window.isVisible || handle.window.isMiniaturized || handle.hasActiveHandoff {
            // Not deminiaturized: that animates the window back on screen right after ⌘Q.
            // The flag stops a minimized window from protecting the tab forever.
            if handle.window.isMiniaturized {
                handle.hiddenForQuit = true
            }
            handle.cancelWorkflow()
            handle.handoffSession.cancelAndHide()
            handle.handoffPresented = false
            WindowPresenter.shared.forget(handle)
        }
        updateActivationPolicyIfNoWindowsVisible()
    }

    public func sessions(profile: String, session: String?, limit: Int, offset: Int) async throws -> JSONValue {
        try await BrowserHistoryStore.shared.agentSessions(profile: profile, session: session, limit: limit, offset: offset)
    }

    public func searchHistory(query: String, profile: String?, desktop: Bool, limit: Int, offset: Int) async throws -> [HistoryVisit] {
        if desktop && profile == nil { return try await BrowserHistoryStore.shared.desktopSearch(query: query, limit: limit, offset: offset) }
        guard !desktop, let profile else { throw BrowserHistoryError.invalidSession }
        return try await BrowserHistoryStore.shared.agentSearch(query: query, profile: StoreId.normalizeProfile(profile), limit: limit, offset: offset)
    }

    public func requestHandoff(tabId: String, message: String) async throws -> HistoryHandoff {
        let handle = try resolveTargetTabForShow(tabId: tabId)
        guard handle.historySession != nil else { throw WorkflowProblem("A durable handoff requires a persistent profile. Use show --wait for an ephemeral tab.") }
        return try await withActiveTab(handle) {
            let reply = try await presentWindowAfterPresence(for: handle, message: message, resetDefaultIfNil: true, claim: true)
            guard let id = reply.requestId else { throw BrowserHistoryError.invalidHandoff }
            return try await SessionHandoffs.shared.status(id)
        }
    }

    public func listPasskeys(profile: String) async throws -> [PasskeySummary] {
        let name = try passkeyProfile(profile)
        let store = passkeyStore
        return try await Task.detached { try store.records(profile: name, rpID: nil).map(PasskeySummary.init) }.value
    }

    public func deletePasskey(profile: String, credentialId: String) async throws -> Bool {
        let name = try passkeyProfile(profile)
        guard let id = Base64URL.decode(credentialId) else { throw WorkflowProblem("Invalid credential ID.") }
        let store = passkeyStore
        let deleted = try await Task.detached { try store.delete(profile: name, credentialID: id) }.value
        if deleted { logStderr("Deleted passkey \(credentialId.prefix(8))… from profile \(name)") }
        return deleted
    }

    private func passkeyProfile(_ profile: String) throws -> String {
        guard !StoreId.isEphemeralProfile(profile) else {
            throw WorkflowProblem("Ephemeral tabs keep passkeys in memory and drop them when the tab closes.")
        }
        return try StoreId.normalizeProfile(profile)
    }

    public func handoffStatus(id: String) async throws -> HistoryHandoff {
        try await SessionHandoffs.shared.status(id)
    }

    public func showWindowAndWait(tabId: String?, message: String?) async throws -> HandoffResult {
        let handle = try resolveTargetTabForShow(tabId: tabId)
        return try await withActiveTab(handle) {
            try await presentWindowAfterPresence(for: handle, message: message, resetDefaultIfNil: true, claim: true)
            handle.passiveWaiters += 1
            defer { handle.passiveWaiters -= 1 }
            return await handle.waitForHandoff()
        }
    }

    private func resolveTargetTabForShow(tabId: String?) throws -> TabHandle {
        if let tabId {
            _ = try requireOpenRecord(tabId: tabId)
            return try requireTabHandle(tabId: tabId)
        }
        guard let targetId = tabOrder.last(where: { tabs[$0] != nil }),
              let handle = tabs[targetId]
        else {
            throw WebKitEngineError.noOpenTabs
        }
        guard !handle.workflowActive else { throw WorkflowProblem("A workflow owns this tab.") }
        return handle
    }

    /// Starts the handoff and queues the window. Presence is read off the main thread, so the
    /// window can appear a moment after this returns.
    @discardableResult
    func presentWindow(for handle: TabHandle, message: String?, resetDefaultIfNil: Bool, claim: Bool = false, now: Bool = false) throws -> PresentationOutcome {
        try prepareWindow(for: handle, message: message, resetDefaultIfNil: resetDefaultIfNil, claim: claim)
        return WindowPresenter.shared.presentSoon(handle, now: now)
    }

    /// Starts the handoff, reads presence off the main thread, then shows or queues the window.
    @discardableResult
    func presentWindowAfterPresence(for handle: TabHandle, message: String?, resetDefaultIfNil: Bool, claim: Bool = false, now: Bool = false, approval: Bool = false) async throws -> PresentReply {
        let token = try prepareWindow(for: handle, message: message, resetDefaultIfNil: resetDefaultIfNil, claim: claim)
        let requestID = handle.requestID
        let outcome = await WindowPresenter.shared.present(handle, now: now, approval: approval)
        guard tabs[handle.tabId] === handle else { throw SessionError.tabClosed(tabId: handle.tabId) }
        _ = try handle.handoffSession.poll(expectedToken: token)
        return PresentReply(message: Self.showMessage(handle, outcome), tabId: handle.tabId,
                            profile: handle.profile, presentation: outcome, waitToken: token, requestId: requestID)
    }

    @discardableResult
    private func prepareWindow(for handle: TabHandle, message: String?, resetDefaultIfNil: Bool, claim: Bool) throws -> String {
        try handle.requireLocalControl()
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instruction = trimmed?.isEmpty == false ? trimmed : (resetDefaultIfNil && !handle.hasActiveHandoff && handle.requestID == nil ? HandoffDefaults.showMessage : nil)
        try SessionHandoffs.shared.begin(handle, message: instruction, claim: claim)
        if !handle.hasActiveHandoff { handle.sessionPage.request = nil }
        if claim || trimmed?.isEmpty == false {
            handle.sessionPage.request = handle.requestID ?? handle.sessionPage.request ?? UUID().uuidString
        }
        handle.handoffPresented = true
        handle.hiddenForQuit = false
        let token = handle.handoffSession.beginPresentation(message: instruction) { [weak handle] in
            if let handle { WindowPresenter.shared.handoffEnded(handle) }
        }
        handle.footerView.updateLocation(url: handle.webView.url)
        installPhoneAction(for: handle)
        return token
    }

    private static func showMessage(_ handle: TabHandle, _ outcome: PresentationOutcome) -> String {
        let verb = outcome.isPending ? "Waiting to show window" : "Shown window"
        return "\(verb) for \(handle.tabId) (profile: \(handle.profile))"
    }

    public func presentWindow(tabId: String, message: String?, claim: Bool, now: Bool) async throws -> PresentReply {
        let handle = try resolveTargetTabForShow(tabId: tabId)
        return try await withActiveTab(handle) {
            try await presentWindowAfterPresence(for: handle, message: message,
                                                 resetDefaultIfNil: claim || !handle.window.isVisible, claim: claim, now: now)
        }
    }

    public func awaitHandoff(tabId: String, token: String?, timeoutSecs: Double) async throws -> HandoffPoll {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)
        guard let expected = token ?? handle.handoffSession.presentationToken else {
            throw WorkflowProblem("No handoff was shown in \(tabId). Show it first with `vapor-browser show \(tabId) --message \"...\"`.")
        }
        let deadline = Date().addingTimeInterval(max(0, timeoutSecs))
        while true {
            guard tabs[tabId] === handle else { throw SessionError.tabClosed(tabId: tabId) }
            let result = try handle.handoffSession.poll(expectedToken: expected)
            handle.lastActiveAtMs = Self.nowMs()
            if let result {
                return HandoffPoll(status: result.status, tabId: tabId, url: result.url, title: result.title)
            }
            if Date() >= deadline {
                return HandoffPoll(status: "needsYou", tabId: tabId, url: handle.webView.url?.absoluteString ?? "",
                                   title: handle.webView.title ?? "", presentation: handle.presentation, waitToken: expected)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    public func presence() async throws -> PresenceReport {
        await WindowPresenter.shared.report()
    }

    public func listWindows() async throws -> [BrowserWindowInfo] {
        tabOrder.compactMap { id in
            guard let handle = tabs[id], !handle.phoneHeld else { return nil }
            let window = handle.window
            let waiting = handle.presentation?.isPending == true && handle.hasActiveHandoff
            guard handle.inTabBar || window.isVisible || window.isMiniaturized || waiting else { return nil }
            let handoff: String? = handle.hasActiveHandoff ? "needsYou"
                : (handle.handoffSession.returnedToAgent && (handle.inTabBar || window.isVisible) ? "returned" : nil)
            return BrowserWindowInfo(
                tabId: handle.tabId, profile: handle.profile,
                url: handle.webView.url?.absoluteString ?? "", title: handle.webView.title ?? "",
                visible: window.isVisible, minimized: window.isMiniaturized,
                frontmost: NSApp.isActive && window.isKeyWindow, handoff: handoff,
                presentation: handle.hasActiveHandoff ? handle.presentation : nil)
        }
    }

    public func setProfileIcon(profile: String, icon: String) async throws -> JSONValue {
        guard let workspace, profileNames.contains(profile) else { throw ProfileIconError.unknownProfile }
        try await workspace.setIcon(icon, for: .named(profile))
        return .object(["profile": .string(profile), "icon": .string(icon)])
    }

    /// Returns a summary of known profiles, their deterministic store UUIDs, and open tab counts.
    public func profilesSummary() async -> JSONValue {
        let persistedIdentifiers = await WKWebsiteDataStore.allDataStoreIdentifiers
        let openTabs = ledger.listTabs(profile: nil)
        var countsByProfile: [String: Int] = [:]
        for tab in openTabs {
            countsByProfile[tab.profile, default: 0] += 1
        }
        let persistedSet = Set(persistedIdentifiers)

        let sortedProfiles = profileNames

        let profileEntries: [JSONValue] = sortedProfiles.map { profile in
            let uuid = StoreId.uuid(for: profile)
            return .object([
                "profile": .string(profile),
                "storeId": .string(uuid.uuidString),
                "openTabs": .int(Int64(countsByProfile[profile] ?? 0)),
                "persisted": .bool(persistedSet.contains(uuid)),
                "icon": .string(workspace?.iconName(for: .named(profile)) ?? "auto"),
            ])
        }

        return .object([
            "profiles": .array(profileEntries),
            "icons": .array(BrowserWorkspace.iconNames.map(JSONValue.string)),
            "persistedStoreCount": .int(Int64(persistedIdentifiers.count)),
        ])
    }

    func readTabID(session: String) throws -> String {
        let id = UUID(uuidString: session)?.uuidString
        guard let id, let tab = tabs.values.first(where: { !$0.phoneHeld && $0.historySession?.id == id })
        else { throw BrowserReadFailure.scope }
        return tab.tabId
    }

    func workflowTab(_ id: String) throws -> TabHandle { try requireTabHandle(tabId: id) }

    func openTabHandles(profile: String?) -> [TabHandle] {
        tabOrder.compactMap { id in
            guard let handle = tabs[id], !handle.phoneHeld else { return nil }
            if let profile, handle.profile != profile { return nil }
            return handle
        }
    }

    func withBusyTab<T>(tabId: String, _ body: @MainActor (TabHandle) async throws -> T) async throws -> T {
        let handle = try requireTabHandle(tabId: tabId)
        return try await withActiveTab(handle) {
            try await body(handle)
        }
    }

    func bumpSnapshotEpochOnScroll(tabId: String) {
        let currentURL = tabs[tabId]?.webView.url?.absoluteString ?? ""
        _ = try? ledger.navigate(tabId: tabId, url: currentURL)
    }

    func invalidateWorkflowRefs(_ handle: TabHandle) throws {
        _ = try ledger.navigate(tabId: handle.tabId, url: handle.webView.url?.absoluteString ?? "")
    }

    func withWorkflow<T>(tabId: String, _ body: @MainActor (TabHandle, URL, String) async throws -> T) async throws -> T {
        let handle = try requireTabHandle(tabId: tabId)
        guard handle.inFlightCount == 0, !handle.hasActiveHandoff, !handle.webView.isLoading,
              !StoreId.isEphemeralProfile(handle.profile), let url = handle.webView.url else {
            throw WorkflowProblem("Choose an idle, loaded tab in a persistent profile. Finish any active handoff first.")
        }
        let origin = try LearnedWorkflow.origin(of: url)
        handle.workflowActive = true
        handle.workflowCancelled = false
        defer { handle.workflowActive = false }
        return try await withActiveTab(handle) { try await body(handle, url, origin) }
    }

    // MARK: - Helpers

    private func withActiveTab<T>(
        _ handle: TabHandle,
        _ body: @MainActor () async throws -> T
    ) async throws -> T {
        try handle.requireLocalControl()
        handle.lastActiveAtMs = Self.nowMs()
        handle.inFlightCount += 1
        defer {
            handle.inFlightCount = max(0, handle.inFlightCount - 1)
            handle.lastActiveAtMs = Self.nowMs()
        }
        return try await body()
    }

    private func currentActivitySnapshots() -> [TabActivitySnapshot] {
        tabs.values.map { handle in
            TabActivitySnapshot(
                tabId: handle.tabId,
                lastActiveAtMs: handle.lastActiveAtMs,
                isVisible: handle.inTabBar || handle.window.isVisible,
                isBusy: handle.inFlightCount > 0,
                hasActiveHandoff: handle.hasActiveHandoff,
                isMiniaturized: handle.isMinimizedByPerson
            )
        }
    }

    static func nowMs() -> UInt64 {
        UInt64(max(0, Date().timeIntervalSince1970 * 1000))
    }

    private func dataStore(for normalizedProfile: String) -> WKWebsiteDataStore {
        if let cached = dataStores[normalizedProfile] {
            return cached
        }
        let storeId = StoreId.uuid(for: normalizedProfile)
        let store = WKWebsiteDataStore(forIdentifier: storeId)
        dataStores[normalizedProfile] = store
        return store
    }

    private func requireOpenRecord(tabId: String) throws -> TabRecord {
        if let record = ledger.tab(for: tabId) {
            return record
        }
        if ledger.closedTabs.contains(tabId) {
            throw SessionError.tabClosed(tabId: tabId)
        }
        throw SessionError.tabNotFound(tabId: tabId)
    }

    func requireTabHandle(tabId: String) throws -> TabHandle {
        guard let handle = tabs[tabId] else {
            if ledger.closedTabs.contains(tabId) {
                throw SessionError.tabClosed(tabId: tabId)
            }
            throw SessionError.tabNotFound(tabId: tabId)
        }
        try handle.requireLocalControl()
        guard !handle.workflowActive else { throw WorkflowProblem("A workflow owns this tab.") }
        return handle
    }

    private func normalizeURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return URL(string: "about:blank")!
        }
        if trimmed.contains("://")
            || trimmed.hasPrefix("about:")
            || trimmed.hasPrefix("data:")
            || trimmed.hasPrefix("file:")
        {
            guard let url = URL(string: trimmed) else {
                throw WebKitEngineError.invalidURL(trimmed)
            }
            return url
        }
        guard let url = URL(string: "https://\(trimmed)") else {
            throw WebKitEngineError.invalidURL(trimmed)
        }
        return url
    }

    @discardableResult
    private func validateJSActionResult(
        _ rawResult: Any?, action: String, submitting: Bool = false
    ) throws -> JSActionResponse {
        guard let jsonString = rawResult as? String,
              let decoded = try? JSONDecoder().decode(JSActionResponse.self, from: Data(jsonString.utf8))
        else {
            throw WebKitEngineError.jsActionFailed(
                submitting ? lostSubmitReply : "Unexpected JS response while performing \(action)"
            )
        }
        if !decoded.ok {
            throw WebKitEngineError.jsActionFailed(decoded.error ?? (submitting ? lostSubmitReply : "Failed to \(action)"))
        }
        if submitting, decoded.submission == nil {
            throw WebKitEngineError.jsActionFailed(lostSubmitReply)
        }
        return decoded
    }

    private func updateActivationPolicyIfNoWindowsVisible() {
        let anyVisible = tabs.values.contains { $0.window.isVisible }
        if !keepDockIcon, !anyVisible, hasVisibleDesktopWindow?() != true {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func makeWindowTitle(profile: String, tabId: String, pageTitle: String) -> String {
        let trimmed = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Vapor Browser — \(profile) [\(tabId)]"
        }
        return "\(trimmed) — \(profile) [\(tabId)]"
    }

    private static func convertToJSONValue(_ raw: Any?) -> JSONValue {
        guard let raw else {
            return .null
        }
        if raw is NSNull {
            return .null
        }
        if let str = raw as? String {
            return .string(str)
        }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            let doubleVal = num.doubleValue
            if doubleVal.isFinite && doubleVal.rounded() == doubleVal,
               doubleVal >= Double(Int64.min),
               doubleVal <= Double(Int64.max)
            {
                return .int(num.int64Value)
            }
            return .double(doubleVal)
        }
        if let arr = raw as? [Any] {
            return .array(arr.map { convertToJSONValue($0) })
        }
        if let dict = raw as? [String: Any] {
            var mapped: [String: JSONValue] = [:]
            for (k, v) in dict {
                mapped[k] = convertToJSONValue(v)
            }
            return .object(mapped)
        }
        return .string(String(describing: raw))
    }
}
