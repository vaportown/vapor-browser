// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporBrowserUI
import WebKit

extension TabHandle {
    func requireLocalControl() throws {
        guard !handoffSession.isPickingElement else {
            throw WorkflowProblem("Wait for the person to finish selecting an element.")
        }
        guard !phoneHeld else { throw WorkflowProblem("This tab is in use on iPhone. Wait for the handoff to finish.") }
    }

    #if compiler(>=6.2)
    /// A receiver must name the same document independently of its pairing.
    /// The general tab API stays closed while ownership is on the phone.
    // spec[ref view.browser.pin]
    fileprivate func watchDocument() -> BrowserWatchDocument? {
        guard historySession != nil, hasActiveHandoff, !workflowActive, !handoffSession.isPickingElement,
              !sessionPage.previewing, sessionPage.document.pending == nil, !webView.isLoading,
              let request = requestID, sessionPage.request == request, let handoff = UUID(uuidString: request),
              handoff.uuidString.utf8.elementsEqual(request.utf8), let link = sessionPage.link, link.isValid,
              let session = link.sessionId, let task = link.taskId,
              (try? StoreId.normalizeProfile(profile)) == profile else { return nil }
        if !phoneHeld { observeSessionPage() }
        guard let document = UUID(uuidString: sessionPage.document.id) else { return nil }
        return try? BrowserWatchDocument(handoff: handoff, document: document, session: session, task: task,
                                         tab: tabId, profile: profile)
    }
    #endif

    fileprivate func holdForPhone(_ value: Bool) {
        // Stopping the stream gives the tab back to the Mac owner. The agent
        // waits for an explicit Return to agent or Cancel in the handoff.
        if value || !handoffSession.isActive { phoneHeld = value }
        delegate.phoneHeld = value
        passkeyBridge.suspendedForPhone = value
        updateLocalNavigationAccess()
        delegate.filePicker.cancel()
        networkTapExchanges.removeAll()
    }
}

extension WebKitEngine {
    /// An ordinary waiting CLI keeps its continuation. Other operations must
    /// finish before a person can offer a specific, persistent handoff.
    /// spec[impl view.remote.input-confined]
    func installPhoneAction(for handle: TabHandle) {
        #if compiler(>=6.2)
        guard #available(macOS 26, *), !handle.workflowActive, !handle.handoffSession.isPickingElement,
              handle.historySession != nil,
              let id = handle.requestID, let handoff = UUID(uuidString: id) else { return }
        handle.handoffSession.onEndSharing = { [weak handle] in
            guard let handle else { return }
            PhoneSharing.withdraw(from: handle.window)
            if !handle.delegate.phoneHeld { handle.phoneHeld = false }
        }
        handle.delegate.allowsPhoneNavigation = { [weak handle] url in
            guard let handle else { return false }
            return PhoneSharing.allowsNavigation(from: handle.window, to: url)
        }
        handle.delegate.phoneLoading = { [weak handle] loading in
            guard let handle, handle.delegate.phoneHeld else { return }
            PhoneSharing.loading(loading, in: handle.window)
        }
        handle.delegate.endPhoneSession = { [weak handle] in
            guard let handle, handle.delegate.phoneHeld else { return }
            PhoneSharing.interrupted(in: handle.window)
        }
        handle.passkeyBridge.onSuspendedRequest = handle.delegate.endPhoneSession
        let present: @MainActor (PhoneServices) -> Void = { [weak self, weak handle] services in
            guard let handle, let self, handle.requestID == id else { services.stopWatch(); return }
            PhoneSharing.present(handoff: handoff, window: handle.window, view: handle.webView,
                                 document: handle.phoneDocument, footer: handle.footerView, matches: { [weak handle] in
                guard let handle else { return false }
                return handle.requestID == id && handle.hasActiveHandoff && !handle.workflowActive
                    && !handle.handoffSession.isPickingElement
                    && handle.inFlightCount == handle.passiveWaiters
                    && !handle.footerView.isLinkEntryVisible
            }, hold: { [weak self, weak handle] held in
                guard let handle else { return }
                handle.holdForPhone(held)
                // An agent's old page references cannot follow a phone click.
                try? self?.invalidateWorkflowRefs(handle)
            }, complete: { [weak handle] in
                guard let handle, handle.requestID == id, handle.hasActiveHandoff else { return }
                handle.handoffSession.returnToAgent()
            }, owner: { [weak handle] in handle?.watchDocument() }, services: services)
        }
        handle.footerView.onPhone = { present(.live) }
        #if canImport(VaporWatchTransport) && VAPOR_BROWSER_PRIVATE_WATCH
        handle.footerView.onMacWatch = nil
        if handle.watchDocument() != nil {
            handle.footerView.onMacWatch = { [weak handle] in
                guard let handle, handle.requestID == id, let page = handle.watchDocument() else { return }
                #if VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport)
                present(.chooseWatchDestination(page))
                #else
                present(.watchOnMac(page))
                #endif
            }
        }
        #endif
        #endif
    }
}
