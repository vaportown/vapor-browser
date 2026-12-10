// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore

/// Ephemeral tabs and workflow review windows announce only opaque live IDs to other Vapor
/// processes. Their instructions, addresses, account profiles and navigation never enter this channel.
@MainActor
final class TransientHandoffs: NSObject {
    static let shared = TransientHandoffs()
    private let center = DistributedNotificationCenter.default()
    private static let query = Notification.Name("town.vapor.browser.live-handoffs.query")
    private static let reply = Notification.Name("town.vapor.browser.live-handoffs.reply")
    private let processID = UUID().uuidString
    private var open: [String: Entry] = [:]
    private var replies: [String: [String: HistoryHandoff]] = [:]

    private final class Entry {
        weak var tab: TabHandle?
        let summary: HistoryHandoff
        let kind: String
        let claimed: Bool
        init(tab: TabHandle, summary: HistoryHandoff, kind: String, claimed: Bool) {
            self.claimed = claimed
            self.tab = tab
            self.summary = summary
            self.kind = kind
        }
    }

    private override init() {
        super.init()
        center.addObserver(self, selector: #selector(receiveQuery), name: Self.query, object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(receiveReply), name: Self.reply, object: nil, suspensionBehavior: .deliverImmediately)
    }

    func present(_ tab: TabHandle, message: String?, claim: Bool) throws {
        let previous = open.values.first { $0.tab === tab }
        if let previous, let message, message != previous.summary.message, previous.claimed || claim {
            throw BrowserHistoryError.conflictingRequest
        }
        let id = previous?.summary.id ?? "live-" + UUID().uuidString
        let kind = tab.workflowActive ? "workflow" : "private"
        let summary = HistoryHandoff(id: id, sessionID: id, tabID: tab.tabId, profile: tab.profile, ownerID: processID,
                                     message: message ?? previous?.summary.message ?? HandoffDefaults.showMessage,
                                     status: .needsYou, requestedAt: previous?.summary.requestedAt ?? Date())
        open[id] = Entry(tab: tab, summary: summary, kind: kind, claimed: claim || previous?.claimed == true)
        tab.handoffSession.onCompletion = { [weak self] _ in self?.open.removeValue(forKey: id) }
    }

    func focus(_ id: String) -> Bool {
        guard let tab = open[id]?.tab, tab.hasActiveHandoff else { return false }
        NSApp.setActivationPolicy(.regular)
        if tab.window.isMiniaturized { tab.window.deminiaturize(nil) }
        tab.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func list() async -> [HistoryHandoff] {
        let token = UUID().uuidString
        open = open.filter { $0.value.tab?.hasActiveHandoff == true }
        replies[token] = open.mapValues(\.summary)
        center.postNotificationName(Self.query, object: token, userInfo: ["sender": processID], deliverImmediately: true)
        try? await Task.sleep(for: .milliseconds(160))
        return Array((replies.removeValue(forKey: token) ?? [:]).values)
    }

    @objc private func receiveQuery(_ note: Notification) {
        guard let token = note.object as? String, UUID(uuidString: token) != nil,
              let sender = note.userInfo?["sender"] as? String, sender != processID else { return }
        let active = open.values.filter { $0.tab?.hasActiveHandoff == true }
        guard !active.isEmpty else { return }
        let rows = active.map { ["id": $0.summary.id, "kind": $0.kind, "at": String($0.summary.requestedAt.timeIntervalSince1970)] }
        center.postNotificationName(Self.reply, object: token, userInfo: ["rows": rows], deliverImmediately: true)
    }

    @objc private func receiveReply(_ note: Notification) {
        guard let token = note.object as? String, var found = replies[token],
              let rows = note.userInfo?["rows"] as? [[String: String]] else { return }
        for row in rows.prefix(128) {
            guard let id = row["id"], id.hasPrefix("live-"), UUID(uuidString: String(id.dropFirst(5))) != nil,
                  let raw = row["at"], let at = Double(raw), at.isFinite, (0...Date.now.timeIntervalSince1970 + 5).contains(at),
                  let kind = row["kind"], kind == "workflow" || kind == "private", found[id] == nil else { continue }
            let workflow = kind == "workflow"
            found[id] = HistoryHandoff(id: id, sessionID: id, tabID: nil, profile: workflow ? "Workflow" : "Ephemeral",
                                       ownerID: "", message: workflow ? "Review the browser workflow" : "Continue in the private browser tab",
                                       status: .needsYou, requestedAt: Date(timeIntervalSince1970: at))
        }
        replies[token] = found
    }
}
