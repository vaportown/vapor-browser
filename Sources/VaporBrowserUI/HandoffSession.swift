// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit

@MainActor
package final class HandoffWindow: NSWindow {
    var offscreen = false
    var shortcut: ((NSEvent) -> Bool)?
    package override var canBecomeKey: Bool { !offscreen && super.canBecomeKey }
    package override var canBecomeMain: Bool { !offscreen && super.canBecomeMain }
    package override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        offscreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    #if compiler(>=6.2) && VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
    weak var phoneWatch: BrowserWatchHold?
    #endif
    enum Navigation: String { case back = "[", forward = "]", reload = "r" }
    var navigate: ((Navigation) -> Bool)?

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if shortcut?(event) == true { return true }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if modifiers == .command, let key = event.charactersIgnoringModifiers?.lowercased(),
           let action = Navigation(rawValue: key), navigate?(action) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

#if compiler(>=6.2) && VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
extension HandoffWindow: BrowserWatchPhoneWindow {
    var permitsPhoneWatch: Bool {
        NSApp.isActive && isKeyWindow && isOnActiveSpace && occlusionState.contains(.visible)
    }
}
#endif

/// Owns one window's human handoff, including late waiters and native close actions.
@MainActor
public final class HandoffSession: NSObject, NSWindowDelegate {
    public private(set) var isActive = true
    public private(set) var result: HandoffResult?
    public var onCompletion: ((HandoffResult) -> Void)?
    public var onWindowHidden: (() -> Void)?
    package var onEndSharing: (() -> Void)?

    var onDismissTab: (() -> Void)?
    var onStateChange: (() -> Void)?
    private let backing: NSWindow
    private var window: NSWindow { footer.window ?? backing }
    let footer: HandoffFooterView
    package var favicon: (url: URL, icon: HistoryIcon)? {
        didSet { onStateChange?() }
    }
    private let snapshot: (String) -> HandoffResult
    private var waiters: [CheckedContinuation<HandoffResult, Never>] = []
    private var isTornDown = false
    private var historyObserver: NSKeyValueObservation?
    private weak var navigationPage: WKWebView?
    private var signInHelp: Task<Void, Never>?
    private var showingSheet = false
    package var navigationSuspended = false {
        didSet { footer.navigationSuspended = navigationSuspended || showingSheet }
    }
    private var picker: BrowserElementPicker?
    private var pickWaiters: [CheckedContinuation<BrowserPickedElement?, Never>] = []
    package var isPickingElement: Bool { picker != nil }
    package private(set) var pickedElement: BrowserPickedElement?
    var pendingWaiterCount: Int { waiters.count }

    public init(window: NSWindow, footer: HandoffFooterView, snapshot: @escaping (String) -> HandoffResult) {
        self.backing = window
        self.footer = footer
        self.snapshot = snapshot
        super.init()
        window.delegate = self
        footer.onDone = { [weak self] in
            if let picker = self?.picker { picker.approve() }
            else { self?.returnToAgent() }
        }
        footer.onCancel = { [weak self] in self?.cancelAndHide() }
        footer.onHide = { [weak self] in self?.cancelAndHide() }
    }

    /// The button, window shortcuts, and WebKit gestures follow the same handoff state.
    // spec[impl ui.button.effect]
    package func connectNavigation(to page: WKWebView, onActivity: @escaping () -> Void) {
        guard let window = backing as? HandoffWindow else { return }
        navigationPage = page
        historyObserver = page.observe(\.canGoBack, options: [.initial, .new]) { [weak self] page, _ in
            Task { @MainActor [weak self] in
                guard let self, !isTornDown else { return }
                footer.canGoBack = page.canGoBack
            }
        }
        window.navigate = { [weak self, weak page] action in
            guard let self, let page, !isTornDown, footer.allowsNavigation, self.window.attachedSheet == nil else {
                return false
            }
            switch action {
            case .back:
                guard page.canGoBack else { return false }
                page.goBack()
            case .forward:
                guard page.canGoForward else { return false }
                page.goForward()
            case .reload: page.reload()
            }
            onActivity()
            return true
        }
        footer.onNavigationChange = { [weak page] allowed in
            if page?.allowsBackForwardNavigationGestures != allowed {
                page?.allowsBackForwardNavigationGestures = allowed
            }
        }
        footer.onBack = { [weak window] in _ = window?.navigate?(.back) }
    }

    public func windowWillBeginSheet(_ notification: Notification) {
        showingSheet = true
        footer.navigationSuspended = true
    }

    public func windowDidEndSheet(_ notification: Notification) {
        showingSheet = false
        footer.navigationSuspended = navigationSuspended
    }

    #if compiler(>=6.2) && VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
    public func windowDidResignKey(_ notification: Notification) {
        (window as? HandoffWindow)?.withdrawPhoneWatch(ifResigning: notification.object as AnyObject?)
    }
    #endif

    /// A tab opened from a session can browse without creating a question
    /// for the person or completing somebody else's request.
    package func beginBrowsing(openLink: Bool = false) throws {
        guard !isTornDown, !isPickingElement, waiters.isEmpty, !isActive || onCompletion == nil else {
            throw WorkflowProblem("Finish the request in this tab before opening a link.")
        }
        if isActive, presentation != nil { complete(status: "cancelled") }
        stopWatchingEmbeddedSignIn()
        isActive = false
        result = nil
        pickedElement = nil
        footer.beginBrowsing()
        onStateChange?()
        if openLink { footer.showLinkEntry() }
    }

    package func beginElementPick(in webView: WKWebView, message: String?, forPrompt: Bool = false,
                                  returnToDraft: (() -> Void)? = nil) throws {
        guard !isTornDown, isActive, picker == nil, waiters.isEmpty,
              let parent = webView.superview, parent === footer.superview, webView.window === window,
              window.attachedSheet == nil, !footer.isLinkEntryVisible else {
            throw WorkflowProblem("Finish the request in this tab before selecting an element.")
        }
        let next = try BrowserElementPicker(page: webView, footer: footer)
        next.onFinish = { [weak self, weak next] selection in
            guard let self, let next, picker === next else { return }
            guard let selection else { cancelAndHide(); return }
            pickedElement = selection
            complete(status: "done")
            if forPrompt && !isActive {
                returnToDraft?()
                hideWindow()
            }
        }
        pickedElement = nil
        picker = next
        footer.beginPicking(message: message, forPrompt: forPrompt)
        next.install(in: parent)
    }

    package func waitForElementPick() async -> BrowserPickedElement? {
        guard isPickingElement else { return pickedElement }
        return await withCheckedContinuation { pickWaiters.append($0) }
    }

    package func cancelElementPick() {
        if isPickingElement { cancelAndHide() }
    }

    // Keep the completed snapshot when browsing resumes. An element pick or
    // another presentation on this tab must never answer an earlier poll.
    private struct Presentation {
        let token = UUID().uuidString
        let onEnd: () -> Void
        var result: HandoffResult?
    }
    private var presentation: Presentation?
    package var presentationToken: String? { presentation?.token }
    package var returnedToAgent: Bool { presentation?.result?.status == "done" }

    package func beginPresentation(message: String?, onEnd: @escaping () -> Void) -> String {
        begin(message: message)
        if let presentation { return presentation.token }
        let next = Presentation(onEnd: onEnd)
        presentation = next
        return next.token
    }

    /// A matching presentation returns nil only while it waits for the person.
    package func poll(expectedToken: String) throws -> HandoffResult? {
        guard let presentation, presentation.token == expectedToken else {
            throw WorkflowProblem("This handoff ended: Vapor Browser restarted or another request replaced it. Check the page with a snapshot before continuing.")
        }
        return presentation.result
    }

    /// Explicitly showing a completed window starts a fresh handoff. Updating
    /// an active handoff keeps its existing waiters attached to the same result.
    public func begin(message: String? = nil) {
        guard !isTornDown, !isPickingElement else { return }
        pickedElement = nil
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isActive {
            presentation = nil
            result = nil
            isActive = true
            footer.beginHandoff(message: trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? HandoffDefaults.showMessage)
        } else if let trimmed, !trimmed.isEmpty {
            footer.updateMessage(trimmed)
        }
        watchEmbeddedSignIn()
        onStateChange?()
    }

    // A delegated frame may never call WebAuthn. Only check during a person's
    // handoff, including when the site changes its view without navigating.
    private func watchEmbeddedSignIn() {
        guard signInHelp == nil, let page = navigationPage else { return }
        signInHelp = Task { @MainActor [weak self, weak page] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let page, isActive, !isTornDown else { return }
                guard window.isVisible, !window.isMiniaturized else { continue }
                await refreshEmbeddedSignIn(on: page)
            }
        }
    }

    private func stopWatchingEmbeddedSignIn() {
        signInHelp?.cancel()
        signInHelp = nil
    }

    func refreshEmbeddedSignIn(on page: WKWebView) async {
        guard window.attachedSheet == nil else {
            footer.showEmbeddedSignInHelp(false)
            return
        }
        guard isActive, !isTornDown, footer.allowsNavigation, !footer.isWebAuthnBlocked,
              !page.isLoading, let url = page.url, url.scheme == "https" else { return }
        let result = try? await page.callAsyncJavaScript(
            PasskeyBridge.delegatedPasskeyIframeCheckJS, arguments: [:],
            in: nil, contentWorld: .defaultClient
        )
        guard !Task.isCancelled, isActive, !isTornDown, footer.allowsNavigation, !footer.isWebAuthnBlocked,
              window.attachedSheet == nil, !page.isLoading, page.url == url else { return }
        footer.showEmbeddedSignInHelp(result as? Bool == true)
    }

    public func waitForCompletion() async -> HandoffResult {
        if let result { return result }
        guard isActive else { return snapshot("cancelled") }
        return await withCheckedContinuation { waiters.append($0) }
    }

    /// A picker or link editor can start while presentation is deferred.
    /// Keep its keyboard input out of the underlying page on activation.
    func initialResponder(for page: WKWebView) -> NSResponder {
        if let picker { return picker }
        if footer.isLinkEntryVisible { return footer.linkField }
        return page
    }

    func focusLink() -> Bool {
        guard footer.allowsNavigation || footer.isLinkEntryVisible else { return false }
        footer.showLinkEntry()
        return true
    }

    public func returnToAgent() {
        guard !isPickingElement else { return }
        complete(status: "done")
    }

    public func cancelAndHide() {
        complete(status: "cancelled")
        hideWindow()
    }

    private func hideWindow() {
        if footer.isLinkEntryVisible { footer.hideLinkEntry() }
        if let onDismissTab {
            onWindowHidden?()
            onDismissTab()
            return
        }
        let wasVisible = window.isVisible
        window.orderOut(nil)
        if wasVisible { onWindowHidden?() }
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancelAndHide()
        return false
    }

    public func tearDown() {
        complete(status: "cancelled")
        isTornDown = true
        footer.onDone = nil
        footer.onCancel = nil
        footer.onHide = nil
        historyObserver = nil
        (window as? HandoffWindow)?.navigate = nil
        footer.navigationSuspended = true
        footer.onNavigationChange = nil
        footer.onBack = nil
        footer.onOpenExternal = nil
        footer.onOpenLink = nil
        window.delegate = nil
        onWindowHidden = nil
        onEndSharing = nil
        onCompletion = nil
    }

    private func complete(status: String) {
        guard isActive else { return }
        stopWatchingEmbeddedSignIn()
        picker?.stop()
        picker = nil
        onEndSharing?()
        let completed = snapshot(status)
        result = completed
        presentation?.result = completed
        isActive = false
        footer.finishHandoff(status: status)
        presentation?.onEnd()
        onStateChange?()
        let pending = waiters
        let pendingPicks = pickWaiters
        let selection = pickedElement
        waiters.removeAll()
        pickWaiters.removeAll()
        onCompletion?(completed)
        for continuation in pendingPicks { continuation.resume(returning: selection) }
        for continuation in pending { continuation.resume(returning: completed) }
    }
}
