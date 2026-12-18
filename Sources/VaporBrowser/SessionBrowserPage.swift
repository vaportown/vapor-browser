// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporBrowserUI
import WebKit

@MainActor
final class SessionBrowserPage {
    var link: BrowserSessionLink?
    var document = SessionBrowserDocument()
    var request: String?
    var previewing = false
}

extension TabHandle {
    func invalidateSessionPage() {
        #if compiler(>=6.2)
        if #available(macOS 26, *), delegate.phoneHeld { PhoneSharing.documentChanged(in: window) }
        #endif
        sessionPage.document.leave()
        handoffSession.cancelElementPick()
    }

    func observeSessionPage() {
        guard !phoneHeld, sessionPage.link != nil || handoffSession.isPickingElement else { return }
        if sessionPage.document.observe(webView.url) { handoffSession.cancelElementPick() }
    }

    /// Never give the relay a handoff ID or anything identifying a site.
    /// The phone compares this digest with its signed, encrypted offer.
    // spec[impl notification.browser.private]
    var sessionNeed: SessionBrowserNeed? {
        guard let link = sessionPage.link, hasActiveHandoff, let request = sessionPage.request,
              requestID == nil || requestID == request else { return nil }
        var shared = false
        #if compiler(>=6.2)
        if #available(macOS 26, *), let id = UUID(uuidString: request), phoneHeld {
            shared = PhoneSharing.isOffering(id, in: window)
        }
        #endif
        return SessionBrowserNeed(link: link, kind: handoffSession.isPickingElement ? "pick" : "handoff",
                                  requestId: SessionBrowserNeed.digest(of: request), shared: shared)
    }

    var readyForContext: Bool {
        !phoneHeld && !workflowActive && !hasActiveHandoff && !handoffSession.isPickingElement &&
            !webView.isLoading && !delegate.isLoading && !footerView.isLinkEntryVisible &&
            window.attachedSheet == nil && sessionPage.document.pending == nil
    }

    func sessionTab(forAgent: Bool = false, reference: String? = nil) -> SessionBrowserTab? {
        guard !phoneHeld, let link = sessionPage.link else { return nil }
        observeSessionPage()
        let need = sessionNeed
        let doc = sessionPage.document
        let origin = historySession == nil ? nil : SessionBrowserDocument.origin(webView.url)
        let available = origin != nil && readyForContext
        let selected = forAgent ? doc.context(for: reference) : doc.selection
        return SessionBrowserTab(
            tabId: tabId, link: link, documentId: doc.id,
            origin: origin ?? (historySession == nil ? "Private tab" : "about:blank"),
            profile: historySession == nil ? "Private" : profile,
            requestId: need?.requestId, requestKind: need?.kind,
            canPick: available, canPreview: available, selection: available ? selected : nil)
    }

    /// Resolve against the original DOM node. A page may replace a row
    /// without navigating or changing the selector shown to the person.
    func checkedTab(forAgent: Bool = false, reference: String? = nil) async -> SessionBrowserTab? {
        let candidate = sessionTab(forAgent: forAgent, reference: reference)
        guard let picked = candidate?.selection else { return candidate }
        let live = await ElementPickDocument.stillSelected(picked.element, in: webView)
        guard sessionPage.document.selection?.id == picked.id else { return nil }
        if !live { sessionPage.document.withdraw(picked.id) }
        return sessionTab(forAgent: forAgent, reference: reference)
    }

    /// Preview bytes never enter a prompt or the relay. Skip sensitive pages,
    /// form entry, embedded content, and any page that changes during capture.
    func sessionPreview(documentID: String) async throws -> String? {
        guard !sessionPage.previewing, inFlightCount == 0, readyForContext else { return nil }
        sessionPage.previewing = true
        defer { sessionPage.previewing = false }
        func eligible() async throws -> Bool {
            guard readyForContext, webView.bounds.width >= 1, webView.bounds.height >= 1 else { return false }
            let safe = try await webView.callAsyncJavaScript(
                """
                return document.readyState === 'complete' && !document.designMode.match(/^on$/i) &&
                  !document.querySelector('iframe,frame,embed,object,input:not([type=hidden]),textarea,[contenteditable]')
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            observeSessionPage()
            return safe as? Bool == true && readyForContext && sessionPage.document.id == documentID
        }
        guard try await eligible() else { return nil }
        let config = WKSnapshotConfiguration()
        let bounds = webView.bounds
        config.snapshotWidth = 420
        config.rect = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width,
                             height: min(bounds.height, bounds.width * 0.75))
        let image = try await webView.takeSnapshot(configuration: config)
        guard try await eligible(), let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let bytes = NSBitmapImageRep(cgImage: bitmap).representation(
                using: .jpeg, properties: [.compressionFactor: 0.76]),
              bytes.count <= 256 * 1024 else { return nil }
        return bytes.base64EncodedString()
    }
}

extension WebKitEngine {
    public func sessionTabs() async -> [SessionBrowserTab] {
        var result = [SessionBrowserTab]()
        for key in tabOrder {
            if let handle = tabs[key], let tab = await handle.checkedTab(), tabs[key] === handle {
                result.append(tab)
            }
        }
        return result
    }

    public func sessionNeeds() async -> [SessionBrowserNeed] {
        tabOrder.compactMap { tabs[$0]?.sessionNeed }
    }

    public func openSessionTab(link: BrowserSessionLink) async throws -> SessionBrowserTab {
        guard link.isValid else { throw WorkflowProblem("Choose a session on this Mac.") }
        let info = try await openTab(url: "about:blank", profile: nil, ephemeral: false,
                                     keepOpenOnTimeout: false, agentSessionID: nil, reason: nil, link: link)
        let handle = try requireTabHandle(tabId: info.tabId)
        try focusSessionTab(handle, openLink: true)
        guard let tab = handle.sessionTab() else { throw Self.contextChanged }
        return tab
    }

    private static var contextChanged: WorkflowProblem {
        WorkflowProblem("The page changed or closed. Choose the tab again in Vapor.")
    }

    private func focusSessionTab(_ handle: TabHandle, openLink: Bool = false) throws {
        guard !handle.phoneHeld, !handle.workflowActive else { throw Self.contextChanged }
        bringForward(handle)
        if !handle.hasActiveHandoff && !handle.footerView.isLinkEntryVisible {
            try handle.handoffSession.beginBrowsing(openLink: openLink)
        }
    }

    private func bringForward(_ handle: TabHandle) {
        handle.hiddenForQuit = false
        NSApp.setActivationPolicy(.regular)
        if handle.window.isMiniaturized { handle.window.deminiaturize(nil) }
        handle.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Focus an outstanding request, including while the phone has the
    /// tab. Foregrounding does not release the hold or grant page access.
    // spec[impl view.browser.expand]
    public func focusSessionRequest(link: BrowserSessionLink, requestId: String) async throws {
        guard let handle = SessionBrowserNeed.focusTarget(in: tabs.values, link: link, requestId: requestId,
                                                         current: { $0.sessionNeed }) else { throw Self.contextChanged }
        bringForward(handle)
    }

    public func sessionTabAction(tabId: String, documentId: String, link: BrowserSessionLink,
                                 action: SessionTabAction, requestId: String?) async throws -> SessionBrowserResult {
        guard let handle = tabs[tabId], let tab = handle.sessionTab(), tab.link == link,
              tab.documentId == documentId, tab.requestId == requestId else { throw Self.contextChanged }
        var preview: String?
        var token: String?
        switch action {
        case .focus:
            if requestId != nil {
                // A workflow can be waiting for a person. Only raise the
                // matching window. Leave the workflow in charge of the tab.
                bringForward(handle)
            } else {
                try focusSessionTab(handle)
            }
        case .preview:
            if tab.canPreview { preview = try await handle.sessionPreview(documentID: documentId) }
        case .point:
            guard tab.canPick else { throw Self.contextChanged }
            let id = try startPick(handle, question: "Choose an element for your prompt.", forPrompt: true)
            token = id
            Task { @MainActor [weak handle] in
                guard let handle, handle.sessionPage.document.pending == id else { return }
                _ = await Self.finishPick(handle, id)
            }
        }
        guard tabs[tabId] === handle, let current = await handle.checkedTab(), tabs[tabId] === handle,
              current.link == link,
              current.documentId == documentId else { throw Self.contextChanged }
        return SessionBrowserResult(tab: current, preview: current.canPreview ? preview : nil, selectionId: token)
    }

    private func startPick(_ handle: TabHandle, question: String, forPrompt: Bool) throws -> String {
        guard handle.readyForContext, handle.inFlightCount == 0,
              SessionBrowserDocument.origin(handle.webView.url) != nil else {
            throw WorkflowProblem("Choose a loaded web page and finish its other requests before pointing.")
        }
        handle.sessionPage.document.observe(handle.webView.url)
        let previousApp = forPrompt ? NSWorkspace.shared.frontmostApplication : nil
        if forPrompt {
            try focusSessionTab(handle)
            handle.sessionPage.request = nil
            handle.handoffPresented = true
            // This handoff is not one `show` presented: a later show starts a new wait token.
            handle.presentationToken = nil
            handle.presentationResult = nil
            WindowPresenter.shared.forget(handle)
            handle.handoffSession.begin(message: question)
        } else {
            try presentWindow(for: handle, message: question, resetDefaultIfNil: true, claim: true)
        }
        do {
            try handle.handoffSession.beginElementPick(in: handle.webView, message: question, forPrompt: forPrompt) {
                // Go back to the initiating editor only after an explicit Add.
                // Don't steal focus if the person switched to another app.
                guard let app = previousApp, app.bundleIdentifier == "town.vapor.mac",
                      NSApp.isActive, !app.isHidden, !app.isTerminated else { return }
                NSApp.yieldActivation(to: app)
                app.activate()
            }
            return handle.sessionPage.document.startPick(forPrompt: forPrompt)
        } catch {
            handle.handoffSession.cancelAndHide()
            throw error
        }
    }

    private static func finishPick(_ handle: TabHandle, _ token: String) async -> SessionBrowserSelection? {
        let element = await handle.handoffSession.waitForElementPick()
        handle.observeSessionPage()
        let selection = handle.sessionPage.document.finishPick(token, element)
        if selection != nil { handle.lastActiveAtMs = Self.nowMs() }
        return selection
    }

    public func pickElement(tabId: String, message: String, link: BrowserSessionLink?) async throws -> BrowserPickResult {
        let handle = try requireTabHandle(tabId: tabId)
        guard handle.sessionPage.link == link || (link.map { handle.sessionPage.link?.belongs(to: $0) == true } ?? false) else {
            throw WorkflowProblem("Choose a tab opened by this session with vapor-browser context.")
        }
        let token = try startPick(handle, question: message, forPrompt: false)
        let selection = await Self.finishPick(handle, token)
        return BrowserPickResult(tabId: tabId, selection: selection)
    }

    public func article(link: BrowserSessionLink, documentId: String) async throws -> SessionArticle {
        let selection = try await sessionContext(link: link, id: documentId)
        guard let page = selection.first, page.documentId == documentId, page.canPreview,
              let session = link.sessionId, session == page.link.sessionId else { throw Self.contextChanged }
        let unreadable = WorkflowProblem("Choose a public HTML article without query parameters or a fragment.")
        return try await withWorkflow(tabId: page.tabId) { tab, url, _ in
            guard SessionArticle.source(url) != nil else { throw unreadable }
            @MainActor func current() -> Bool {
                tab.observeSessionPage()
                return self.tabs[page.tabId] === tab && tab.sessionPage.document.id == documentId &&
                    tab.sessionPage.link == page.link && tab.profile == page.profile && tab.webView.url == url &&
                    !tab.webView.isLoading && !tab.delegate.isLoading && !tab.workflowCancelled &&
                    !tab.hasActiveHandoff && !tab.phoneHeld && tab.window.attachedSheet == nil
            }
            guard current() else { throw Self.contextChanged }
            let result = try? await tab.webView.callAsyncJavaScript(SessionArticle.script,
                arguments: ["expected": url.absoluteString], in: nil, contentWorld: .world(name: "VaporReader"))
            guard current() else { throw Self.contextChanged }
            guard let text = result as? String,
                  let article = SessionArticle(documentId: documentId, address: url, extraction: text) else {
                throw unreadable
            }
            return article
        }
    }

    public func sessionContext(link: BrowserSessionLink, id: String?) async throws -> [SessionBrowserTab] {
        let reference = id.flatMap { UUID(uuidString: $0)?.uuidString }
        var current = [SessionBrowserTab]()
        for key in tabOrder {
            guard let handle = tabs[key], let owner = handle.sessionPage.link, owner.belongs(to: link),
                  let tab = await handle.checkedTab(forAgent: true, reference: reference),
                  tabs[key] === handle, tab.link == owner else { continue }
            if id != nil {
                guard let reference, tab.canPick, tab.documentId == reference || tab.selection?.id == reference else {
                    continue
                }
            }
            current.append(tab)
        }
        if id != nil {
            guard current.count == 1, let tab = current.first, let handle = tabs[tab.tabId],
                  handle.sessionTab(forAgent: true, reference: reference) == tab else { throw Self.contextChanged }
            // Lists and previews are polled. Only a specific lookup counts as use.
            handle.lastActiveAtMs = Self.nowMs()
        }
        return current
    }
}
