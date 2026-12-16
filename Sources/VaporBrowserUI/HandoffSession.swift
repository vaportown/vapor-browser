// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit

/// Owns one window's human handoff, including late waiters and native close actions.
@MainActor
public final class HandoffSession: NSObject, NSWindowDelegate {
    public private(set) var isActive = true
    public private(set) var result: HandoffResult?
    public var onCompletion: ((HandoffResult) -> Void)?
    public var onWindowHidden: (() -> Void)?
    package var onEndSharing: (() -> Void)?

    private let window: NSWindow
    private let footer: HandoffFooterView
    private let snapshot: (String) -> HandoffResult
    private var waiters: [CheckedContinuation<HandoffResult, Never>] = []
    private var isTornDown = false
    private var picker: BrowserElementPicker?
    private var pickWaiters: [CheckedContinuation<BrowserPickedElement?, Never>] = []
    package var isPickingElement: Bool { picker != nil }
    package private(set) var pickedElement: BrowserPickedElement?
    var pendingWaiterCount: Int { waiters.count }

    public init(window: NSWindow, footer: HandoffFooterView, snapshot: @escaping (String) -> HandoffResult) {
        self.window = window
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

    /// A tab opened from a session can browse without creating a question
    /// for the person or completing somebody else's request.
    package func beginBrowsing(openLink: Bool = false) throws {
        guard !isTornDown, !isPickingElement, waiters.isEmpty, !isActive || onCompletion == nil else {
            throw WorkflowProblem("Finish the request in this tab before opening a link.")
        }
        isActive = false
        result = nil
        pickedElement = nil
        footer.beginBrowsing()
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

    /// Explicitly showing a completed window starts a fresh handoff. Updating
    /// an active handoff keeps its existing waiters attached to the same result.
    public func begin(message: String? = nil) {
        guard !isTornDown, !isPickingElement else { return }
        pickedElement = nil
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isActive {
            result = nil
            isActive = true
            footer.beginHandoff(message: trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? HandoffDefaults.showMessage)
        } else if let trimmed, !trimmed.isEmpty {
            footer.updateMessage(trimmed)
        }
    }

    public func waitForCompletion() async -> HandoffResult {
        if let result { return result }
        guard isActive else { return snapshot("cancelled") }
        return await withCheckedContinuation { waiters.append($0) }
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
        picker?.stop()
        picker = nil
        onEndSharing?()
        let completed = snapshot(status)
        result = completed
        isActive = false
        footer.finishHandoff(status: status)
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
