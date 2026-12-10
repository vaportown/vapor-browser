// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import Darwin
import VaporBrowserCore
import VaporBrowserUI

/// A PID and its kernel birth time distinguish a restarted process, including PID reuse.
private enum HandoffOwner {
    static let id = "\(getpid()).\(birth(getpid()) ?? "unknown").\(UUID().uuidString)"

    static func ended(_ id: String) -> Bool {
        let pieces = id.split(separator: ".")
        guard pieces.count == 3, let pid = pid_t(pieces[0]), pid > 0 else { return false }
        if let actual = birth(pid), pieces[1] != "unknown" { return String(pieces[1]) != actual }
        return kill(pid, 0) == -1 && errno == ESRCH
    }

    private static func birth(_ pid: pid_t) -> String? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return "\(info.pbi_start_tvsec)-\(info.pbi_start_tvusec)"
    }
}

@MainActor
final class SessionHandoffs: NSObject {
    static let shared = SessionHandoffs()
    private let history = BrowserHistoryStore.shared
    private let center = DistributedNotificationCenter.default()
    private static let focusName = Notification.Name("town.vapor.browser.focus-handoff")
    private static let focusedName = Notification.Name("town.vapor.browser.focused-handoff")
    private var requests: [String: Active] = [:]
    private var acknowledgements: [String: CheckedContinuation<Bool, Never>] = [:]

    private final class Active {
        weak var handle: TabHandle?
        let receipt: DurableHandoffReceipt
        init(_ handle: TabHandle, _ receipt: DurableHandoffReceipt) {
            self.handle = handle
            self.receipt = receipt
        }
    }

    private override init() {
        super.init()
        center.addObserver(self, selector: #selector(receiveFocus), name: Self.focusName, object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(receiveAck), name: Self.focusedName, object: nil, suspensionBehavior: .deliverImmediately)
        Task { try? await recover() }
    }

    func recover() async throws {
        for active in Array(requests.values) where active.receipt.isTerminal {
            await persistCompletion(active.receipt)
        }
        let pending = try await history.pendingHandoffs()
        for owner in Set(pending.map(\.ownerID)) where owner != HandoffOwner.id && HandoffOwner.ended(owner) {
            try await history.interruptHandoffs(ownerID: owner)
        }
    }

    /// Keep terminal intent until SQLite confirms the write. Polls and the Home refresh can
    /// reconcile it after a transient failure, even if the tab has already gone away.
    @discardableResult
    private func persistCompletion(_ receipt: DurableHandoffReceipt) async -> Bool {
        do {
            _ = try await receipt.flush().value
            requests.removeValue(forKey: receipt.id)
            return true
        } catch {
            logStderr("Could not persist handoff completion: " + error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func begin(_ handle: TabHandle, message: String?, claim: Bool) throws -> DurableHandoffReceipt? {
        guard let session = handle.historySession, !handle.workflowActive else {
            try TransientHandoffs.shared.present(handle, message: message, claim: claim)
            return nil
        }
        if let id = handle.requestID, let active = requests[id] {
            try active.receipt.prepare(message: message, claim: claim)
            _ = active.receipt.flush()
            return active.receipt
        }
        let instruction = message ?? HandoffDefaults.showMessage
        guard BrowserHistoryPrivacy.canStoreHandoffMessage(instruction) else { throw BrowserHistoryError.invalidHandoff }
        let id = UUID().uuidString
        let receipt = DurableHandoffReceipt(id: id, session: session, message: instruction,
                                           ownerID: HandoffOwner.id, claimed: claim, predecessor: handle.previousReceipt)
        handle.requestID = id
        requests[id] = Active(handle, receipt)
        handle.handoffSession.onCompletion = { [weak self, weak handle] result in
            guard let self, let handle, handle.requestID == id else { return }
            handle.requestID = nil
            handle.previousReceipt = receipt
            receipt.finish(result.status == "done" ? .done : .cancelled)
            // Another process may be polling this ID. Retry here even if the owner is hidden.
            Task {
                var delay = 250
                while self.requests[id] != nil {
                    if await self.persistCompletion(receipt) { break }
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { break }
                    delay = min(60_000, delay * 4)
                }
            }
        }
        _ = receipt.flush()
        return receipt
    }

    func status(_ id: String) async throws -> HistoryHandoff {
        if let active = requests[id] {
            let stored = try await active.receipt.flush().value
            if stored.status != .needsYou { requests.removeValue(forKey: id) }
            return stored
        }
        guard var result = try await history.handoff(id: id) else { throw BrowserHistoryError.invalidHandoff }
        if result.status == .needsYou, HandoffOwner.ended(result.ownerID) {
            try await history.interruptHandoffs(ownerID: result.ownerID)
            if let updated = try await history.handoff(id: id) { result = updated }
        }
        return result
    }

    func focus(_ handoff: HistoryHandoff) async throws {
        if !handoff.id.hasPrefix("live-"), (try await status(handoff.id)).status != .needsYou {
            throw BrowserHistoryError.invalidHandoff
        }
        if focusLocal(handoff.id) { return }
        let token = UUID().uuidString
        let focused = await withCheckedContinuation { continuation in
            acknowledgements[token] = continuation
            center.postNotificationName(Self.focusName, object: handoff.id, userInfo: ["token": token], deliverImmediately: true)
            Task {
                try? await Task.sleep(for: .seconds(2))
                acknowledgements.removeValue(forKey: token)?.resume(returning: false)
            }
        }
        guard focused else { throw WorkflowProblem("The browser window is no longer available. Refresh history and check its handoff status.") }
    }

    private func focusLocal(_ id: String) -> Bool {
        if id.hasPrefix("live-") { return TransientHandoffs.shared.focus(id) }
        guard let handle = requests[id]?.handle, handle.requestID == id, handle.hasActiveHandoff else { return false }
        NSApp.setActivationPolicy(.regular)
        if handle.window.isMiniaturized { handle.window.deminiaturize(nil) }
        handle.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    @objc private func receiveFocus(_ note: Notification) {
        guard let id = note.object as? String, let token = note.userInfo?["token"] as? String,
              UUID(uuidString: token) != nil, focusLocal(id) else { return }
        center.postNotificationName(Self.focusedName, object: token, userInfo: nil, deliverImmediately: true)
    }

    @objc private func receiveAck(_ note: Notification) {
        guard let token = note.object as? String else { return }
        acknowledgements.removeValue(forKey: token)?.resume(returning: true)
    }
}
