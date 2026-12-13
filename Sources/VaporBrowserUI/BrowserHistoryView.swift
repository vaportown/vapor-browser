// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore

@MainActor
final class BrowserHistoryView: NSView {
    enum Screen: Equatable {
        case timeline
        case results(String)
        case session(String)
    }

    private enum Snapshot: Equatable {
        case timeline([HistorySessionSummary], [HistoryHandoff], Int)
        case visits([HistoryVisit], Screen, Int)
    }
    private var rendered: Snapshot?
    private let history: BrowserHistoryStore?
    private let scroll = BrowserSurface.scrollView()
    private let list = NSStackView()
    private static let pageSize = 25
    private(set) var screen: Screen = .timeline
    private(set) var page = 0
    private var generation = 0
    private var refreshTask: Task<Void, Never>?
    private var changeTask: Task<Void, Never>?
    private var lastRevision: Int64?
    var openURL: (URL) -> Void = { _ in }
    var liveHandoffs: (() async -> [HistoryHandoff])?
    private var transient: [HistoryHandoff] = []
    var checkPendingHandoffs: (() async -> Void)?
    private var nextOwnerCheck = Date.distantPast
    var focusHandoff: (HistoryHandoff) -> Void = { _ in }
    var showSession: (String) -> Void = { _ in }
    var goHome: () -> Void = {}
    var focusAddress: () -> Void = {}

    init(history: BrowserHistoryStore?) {
        self.history = history
        super.init(frame: .zero)
        BrowserSurface.layer(self, color: BrowserSurface.panel)
        let document = BrowserDocumentView()
        BrowserSurface.layer(document)
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        list.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(list)
        let fill = list.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -36)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: document.topAnchor, constant: 26),
            list.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 18),
            list.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            list.widthAnchor.constraint(lessThanOrEqualToConstant: 840), fill,
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -26),
        ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ next: Screen, monitor: Bool = true, resetPosition: Bool = true) {
        screen = next
        if resetPosition {
            page = 0
            scroll.contentView.scroll(to: .zero)
        }
        lastRevision = nil
        refresh()
        changeTask?.cancel()
        guard monitor else { return }
        changeTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                if let self, let window = self.window, window.isVisible, !window.isMiniaturized {
                    await self.checkForChanges()
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func checkForChanges() async {
        var liveChanged = false
        if screen == .timeline {
            let fresh = (await liveHandoffs?() ?? []).filter { $0.status == .needsYou }.sorted { $0.id < $1.id }
            guard !Task.isCancelled, screen == .timeline else { return }
            if transient != fresh {
                transient = fresh
                liveChanged = true
            }
            if case .timeline(_, let pending, _) = rendered, !pending.isEmpty, Date() >= nextOwnerCheck {
                nextOwnerCheck = Date().addingTimeInterval(5)
                await checkPendingHandoffs?()
            }
        }
        guard !Task.isCancelled else { return }
        let revision = try? await history?.revision()
        if liveChanged || revision != lastRevision { refresh() }
    }

    func pause() {
        generation += 1
        refreshTask?.cancel()
        changeTask?.cancel()
    }

    func refresh() {
        generation += 1
        let revisionAtRequest = generation
        refreshTask?.cancel()
        guard let history else {
            switch screen {
            case .timeline: renderTimeline([], handoffs: pending([]))
            case .results(let query): renderVisits([], query: query)
            case .session: renderVisits([], query: nil)
            }
            return
        }
        let screen = screen, offset = page * Self.pageSize, limit = Self.pageSize + 1
        refreshTask = Task { [weak self] in
            do {
                let revision = try await history.revision()
                switch screen {
                case .timeline:
                    let stored = try await history.pendingHandoffs()
                    let sessions = try await history.timeline(limit: limit, offset: offset)
                    guard let self, generation == revisionAtRequest else { return }
                    let handoffs = pending(stored)
                    if needsRender(.timeline(sessions, handoffs, page)) { renderTimeline(sessions, handoffs: handoffs) }
                case .results(let query):
                    let visits = try await history.search(query: query, profile: nil, limit: limit, offset: offset)
                    guard let self, generation == revisionAtRequest else { return }
                    if needsRender(.visits(visits, screen, page)) { renderVisits(visits, query: query) }
                case .session(let id):
                    let visits = try await history.visits(sessionID: id, profile: nil, limit: limit, offset: offset)
                    guard let self, generation == revisionAtRequest else { return }
                    if needsRender(.visits(visits, screen, page)) { renderVisits(visits, query: nil) }
                }
                self?.lastRevision = revision
            } catch {
                guard let self, generation == revisionAtRequest else { return }
                rendered = nil
                reset()
                heading("Browsing history")
                actionRow(icon: "arrow.clockwise", title: "Couldn’t read browsing history", subtitle: "Try again") { [weak self] in self?.refresh() }
            }
        }
    }

    private func needsRender(_ next: Snapshot) -> Bool {
        guard rendered != next else { return false }
        rendered = next
        return true
    }

    private func reset() {
        for view in list.arrangedSubviews { list.removeArrangedSubview(view); view.removeFromSuperview() }
    }

    private func item(_ view: NSView, spaceAfter: CGFloat = 0) {
        list.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        list.setCustomSpacing(spaceAfter, after: view)
    }

    private func heading(_ title: String) {
        let label = BrowserSurface.label(title, size: 25, weight: .semibold)
        label.setAccessibilityRoleDescription("heading")
        item(label, spaceAfter: 15)
    }

    private func section(_ title: String) {
        let label = BrowserSurface.label(title, size: 12, weight: .semibold, color: BrowserSurface.muted, mono: true)
        label.setAccessibilityRoleDescription("heading")
        item(label, spaceAfter: 6)
    }

    private func note(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.textColor = BrowserSurface.muted
        item(label, spaceAfter: 10)
    }

    private func divider() {
        let line = NSView()
        BrowserSurface.layer(line, color: BrowserSurface.rule)
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        item(line, spaceAfter: 13)
    }

    private func actionRow(icon: String, title: String, subtitle: String? = nil, trailing: String? = nil,
                           accent: Bool = false, compact: Bool = false, description: String? = nil, action: @escaping () -> Void) {
        item(BrowserListRow(icon: icon, title: title, subtitle: subtitle, trailing: trailing,
                            accent: accent, compact: compact, description: description, activate: action))
    }

    private func pending(_ stored: [HistoryHandoff]) -> [HistoryHandoff] {
        var seen = Set<String>()
        return (stored + transient).filter { $0.status == .needsYou && seen.insert($0.id).inserted }
            .sorted { ($0.requestedAt, $0.id) < ($1.requestedAt, $1.id) }
    }

    // spec[impl ui.empty.next-action]
    private func renderTimeline(_ sessions: [HistorySessionSummary], handoffs: [HistoryHandoff]) {
        reset()
        if !handoffs.isEmpty {
            heading("Needs you")
            note("Open a request, then choose Return to agent when you’re done.")
            for handoff in handoffs {
                actionRow(icon: "hand.raised", title: handoff.message,
                          subtitle: "\(handoff.profile) · Requested \(Self.timestamp(handoff.requestedAt))",
                          trailing: "Open", accent: true) { [weak self] in self?.focusHandoff(handoff) }
            }
            divider()
        }
        heading("Browsing history")
        if sessions.isEmpty {
            if page == 0, handoffs.isEmpty {
                actionRow(icon: "globe", title: "Enter a web address", subtitle: "Return to history with ⌘Y.", trailing: "⌘L") { [weak self] in
                    self?.focusAddress()
                }
            } else {
                note(page == 0 ? "Pages you visit appear here." : "No more browsing sessions.")
            }
        }
        var lastDay: String?
        for summary in sessions.prefix(Self.pageSize) {
            let session = summary.session, visit = summary.lastVisit
            let day = Self.day(summary.lastActivity)
            if lastDay != day {
                if lastDay != nil { divider() }
                section(day)
                lastDay = day
            }
            let label = session.reason?.nonEmpty ?? visit.map(Self.displayTitle) ?? "Browser session"
            let source = Self.source(session.source, profile: session.profile)
            let count = summary.visitCount
            let detail = [source, "\(count) \(count == 1 ? "visit" : "visits")", visit.flatMap { URL(string: $0.url)?.host }].compactMap { $0 }.joined(separator: " · ")
            actionRow(icon: session.source == .human ? "person" : "terminal", title: label,
                      subtitle: detail, trailing: Self.time(summary.lastActivity) + "  ›") { [weak self] in self?.showSession(session.id) }
        }
        pagination(more: sessions.count > Self.pageSize)
    }

    private func renderVisits(_ visits: [HistoryVisit], query: String?) {
        reset()
        actionRow(icon: "chevron.left", title: "All sessions", compact: true) { [weak self] in self?.goHome() }
        if let query {
            heading(visits.isEmpty ? "No matching pages" : "History results")
            if !visits.isEmpty { note("Results for “\(query)”") }
        } else {
            heading("Session history")
        }
        if query == nil, let first = visits.first {
            let details = [Self.source(first.source, profile: first.profile), first.agentSessionID, first.reason].compactMap { $0 }
            note(details.joined(separator: " · "))
        }
        if visits.isEmpty {
            note(query == nil ? "No recorded pages in this session." : "Try a site, page title, or session description.")
            if let query, let url = BrowserOmnibar.webSearch(query) {
                actionRow(icon: "magnifyingglass", title: "Search DuckDuckGo", subtitle: query) { [weak self] in self?.openURL(url) }
            }
        }
        for visit in visits.prefix(Self.pageSize) {
            let source = Self.source(visit.source, profile: visit.profile)
            let subtitle = [visit.metadata["og:site_name"]?.nonEmpty, visit.url, query == nil ? nil : source].compactMap { $0 }.joined(separator: " · ")
            actionRow(icon: "globe", title: Self.displayTitle(visit), subtitle: subtitle,
                      trailing: Self.timestamp(visit.visitedAt), description: visit.metadata["og:description"]?.nonEmpty ?? visit.metadata["description"]?.nonEmpty) { [weak self] in
                if let url = URL(string: visit.url) { self?.openURL(url) }
            }
        }
        pagination(more: visits.count > Self.pageSize)
    }

    private func pagination(more: Bool) {
        if page > 0 {
            actionRow(icon: "arrow.up", title: "Previous 25", compact: true) { [weak self] in self?.turnPage(-1) }
        }
        if more {
            actionRow(icon: "arrow.down", title: "Next 25", compact: true) { [weak self] in self?.turnPage(1) }
        }
    }

    private func turnPage(_ delta: Int) {
        page += delta
        scroll.contentView.scroll(to: .zero)
        refresh()
    }

    static func displayTitle(_ visit: HistoryVisit) -> String {
        visit.metadata["og:title"]?.nonEmpty ?? visit.title.nonEmpty ?? URL(string: visit.url)?.host ?? visit.url
    }
    private static func source(_ source: HistorySource, profile: String) -> String {
        source == .human ? "You" : "Agent · " + profile
    }
    private static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
    private static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
    private static func timestamp(_ date: Date) -> String { day(date) + " " + time(date) }
}

private final class BrowserDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
