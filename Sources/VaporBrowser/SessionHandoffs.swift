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
        var completion: Task<Void, Error>?
        var message: String
        var write: Task<HistoryHandoff, Error>
        init(handle: TabHandle, message: String, write: Task<HistoryHandoff, Error>) {
            self.handle = handle
            self.message = message
            self.write = write
        }
    }

    private override init() {
        super.init()
        center.addObserver(self, selector: #selector(receiveFocus), name: Self.focusName, object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(receiveAck), name: Self.focusedName, object: nil, suspensionBehavior: .deliverImmediately)
        Task { try? await recover() }
    }

    func recover() async throws {
        let pending = try await history.pendingHandoffs()
        for owner in Set(pending.map(\.ownerID)) where owner != HandoffOwner.id && HandoffOwner.ended(owner) {
            try await history.interruptHandoffs(ownerID: owner)
        }
    }

    /// Set up the durable row before the window can send Done, then serialize later writes per tab.
    @discardableResult
    func begin(_ handle: TabHandle, message: String?) -> Task<HistoryHandoff, Error>? {
        guard let session = handle.historySession, !handle.workflowActive else { return nil }
        if let id = handle.requestID, let active = requests[id] {
            if let message, active.message != message {
                let previous = active.write
                active.message = message
                active.write = Task {
                    _ = try await previous.value
                    return try await history.updateHandoff(id: id, message: message)
                }
            }
            return active.write
        }
        let message = message ?? HandoffDefaults.showMessage
        let id = UUID().uuidString
        let predecessor = handle.completionWrite
        let begin = Task {
            try await predecessor?.value
            return try await history.beginHandoff(id: id, session: session, message: message, ownerID: HandoffOwner.id)
        }
        handle.requestID = id
        let active = Active(handle: handle, message: message, write: begin)
        requests[id] = active
        handle.handoffSession.onCompletion = { [weak self, weak handle] result in
            guard let self, let handle, handle.requestID == id else { return }
            handle.requestID = nil
            let completion = Task {
                defer { self.requests.removeValue(forKey: id) }
                _ = try await active.write.value
                _ = try await self.history.finishHandoff(id: id, status: result.status == "done" ? .done : .cancelled)
            }
            active.completion = completion
            handle.completionWrite = completion
        }
        return begin
    }

    func status(_ id: String) async throws -> HistoryHandoff {
        if let active = requests[id] {
            _ = try await active.write.value
            try await active.completion?.value
        }
        guard var result = try await history.handoff(id: id) else { throw BrowserHistoryError.invalidHandoff }
        if result.status == .needsYou, HandoffOwner.ended(result.ownerID) {
            try await history.interruptHandoffs(ownerID: result.ownerID)
            if let updated = try await history.handoff(id: id) { result = updated }
        }
        return result
    }

    func focus(_ handoff: HistoryHandoff) async throws {
        guard (try await status(handoff.id)).status == .needsYou else { throw BrowserHistoryError.invalidHandoff }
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
