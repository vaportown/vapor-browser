// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporViewport

@MainActor
final class BrowserHistoryView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    typealias Screen = BrowserHistoryFeed.Screen
    private typealias Entry = BrowserHistoryFeed.Entry

    private enum Row {
        case section(String)
        case note(String)
        case request(HistoryHandoff)
        case page(Int)
        case address
        case search(String, URL)
        case clearFilter
        case more
        case retry

        var actionable: Bool {
            switch self {
            case .section, .note: false
            default: true
            }
        }
    }

    private enum Selection: Equatable {
        case entry(String)
        case request(String)
    }

    private typealias Anchor = (id: String, inset: CGFloat)

    private struct Place {
        var anchors: [Anchor] = []
        var opened: Anchor?
        var lastVisibleID: String?
        var selected: Selection?
        var top: CGFloat
        var depth: Int
        var source: HistorySource?
    }

    private let history: BrowserHistoryStore?
    private static let detailedRowHeight: CGFloat = 73
    private let header = HistoryHeader(frame: .zero)
    let scroll = BrowserSurface.scrollView()
    private let table = BrowserTable(frame: .zero)
    private let boundary = VaporPageBoundary(frame: .zero)
    private var rows: [Row] = []
    private(set) var welcome: BrowserWelcomeView?

    func installWelcome(in workspace: BrowserWorkspace) {
        let view = BrowserWelcomeView(frame: bounds)
        view.workspace = workspace
        view.focusAddress = { [weak self] in self?.focusAddress() }
        view.update()
        addSubview(view)
        welcome = view
    }

    private var feed = BrowserHistoryFeed()
    // Two entries in the window's Back list can show the same screen with
    // different visitor filters, selections and scroll positions.
    private var trailIndex = 0
    private var places: [(index: Int, timeline: Bool, place: Place)] = []
    private var restore: Place?
    private var opening: Anchor?
    private(set) var source: HistorySource?
    private(set) var screen: Screen = .timeline
    var loadedCount: Int { feed.entries.count }
    private var generation = 0
    private var refreshTask: Task<Void, Never>?
    private var changeTask: Task<Void, Never>?
    private var failed = false
    private var active = false
    private var selection: Int?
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
        addSubview(header)
        addSubview(scroll)
        header.goBack = { [weak self] in self?.goHome() }
        header.choose = { [weak self] in self?.filter($0) }
        table.install(in: scroll, label: "Browsing history", owner: self)
        table.move = { [weak self] key in self?.navigate(keyCode: key) ?? false }
        table.addSubview(boundary)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let height = min(bounds.height, 48)
        header.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - height)
        table.fitWidth()
        welcome?.frame = bounds
    }

    func resume(monitor: Bool = true) {
        display(screen, at: trailIndex, returning: true, monitor: monitor)
    }

    func discardForwardPositions(after index: Int) {
        places.removeAll { $0.index > index }
    }

    func display(_ next: Screen, at index: Int, returning: Bool, monitor: Bool = true) {
        if active { pause() }
        let resuming = returning && index == trailIndex && next == screen && feed.revision != nil
        if returning {
            restore = places.first { $0.index == index }?.place
        } else if next == .timeline && screen != .timeline {
            // All sessions starts where the previous timeline left off.
            // Further scrolling in this entry must not change the original.
            restore = places.last { $0.timeline }?.place
            restore?.opened = nil
        } else {
            restore = nil
        }
        trailIndex = index
        active = true
        screen = next
        source = restore?.source
        header.update(screen: screen, source: source)
        if resuming {
            // Mounted rows already carry the saved position. A new gesture
            // must win even if another refresh interrupts the first read.
            let opened = restore?.opened
            restore = nil
            request(extend: false, resuming: opened)
        } else {
            clear()
            refresh()
        }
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

    func filter(_ value: HistorySource?) {
        guard source != value else { return }
        source = value
        restore = nil
        header.update(screen: screen, source: value)
        clear()
        refresh()
    }

    private func clear() {
        feed = BrowserHistoryFeed()
        if case .results = screen, history != nil { rows = [.note("Searching history…")] }
        else { rows = [] }
        selection = nil
        failed = false
        table.reloadData()
        scroll.contentView.scroll(to: .zero)
    }

    func checkForChanges() async {
        guard active else { return }
        if screen == .timeline {
            let fresh = (await liveHandoffs?() ?? []).filter { $0.status == .needsYou }.sorted { $0.id < $1.id }
            guard !Task.isCancelled, active, screen == .timeline else { return }
            if transient != fresh {
                transient = fresh
                if feed.revision != nil || history == nil { render(preserving: place()) }
            }
            if !pending.isEmpty, Date() >= nextOwnerCheck {
                nextOwnerCheck = Date().addingTimeInterval(5)
                await checkPendingHandoffs?()
            }
        }
        guard !Task.isCancelled, refreshTask == nil, !failed, let history else { return }
        let revision = try? await history.revision()
        if active, !Task.isCancelled, refreshTask == nil, revision != feed.revision { refresh() }
    }

    private func identity(_ row: Row) -> Selection? {
        switch row {
        case .page(let index): .entry(feed.entries[index].id)
        case .request(let handoff): .request(handoff.id)
        default: nil
        }
    }

    private func place() -> Place {
        let top = scroll.documentVisibleRect.minY
        var result = Place(top: top, depth: loadedCount, source: source)
        if let selection, rows.indices.contains(selection) { result.selected = identity(rows[selection]) }
        if top > 1, let visible = Range(table.rows(in: scroll.documentVisibleRect)) {
            for index in visible where rows.indices.contains(index) {
                guard case .page(let offset) = rows[index] else { continue }
                let id = feed.entries[offset].id
                result.lastVisibleID = id
                if result.anchors.count < 3 {
                    result.anchors.append((id, top - table.rect(ofRow: index).minY))
                }
            }
        }
        return result
    }

    func pause() {
        if active {
            places.removeAll { $0.index == trailIndex }
            // A second Back or Forward may arrive before the first read.
            var saved = restore ?? place()
            if let opening { saved.opened = opening }
            places.append((trailIndex, screen == .timeline, saved))
            if places.count > 16 { places.removeFirst() }
        }
        active = false
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        changeTask?.cancel()
        changeTask = nil
        boundary.update(id: nil) {}
    }

    func refresh() { request(extend: false) }

    private func request(extend: Bool, resuming opened: Anchor? = nil) {
        guard active, !extend || (feed.more && refreshTask == nil) else { return }
        generation += 1
        let token = generation
        boundary.update(id: nil) {}
        refreshTask?.cancel()
        failed = false
        guard let history else {
            render(preserving: restore)
            restore = nil
            return
        }
        let continuation = extend ? feed.entries.last : nil
        let initial = place()
        var saved = restore ?? initial
        if let opened { saved.opened = opened }
        let revision = feed.revision, screen = screen, source = source
        refreshTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let batch = try await history.readFeed(screen, source: source, depth: saved.depth,
                                                       continuation: continuation, revision: revision,
                                                       through: saved.opened?.id ?? saved.lastVisibleID)
                guard let self, token == generation, !Task.isCancelled else { return }
                let appending = extend && batch.revision == revision && batch.pending == feed.pending
                if appending {
                    let start = loadedCount
                    feed.append(batch)
                    appendRows(from: start)
                } else {
                    // The user may already have moved in a resumed document.
                    let live = place()
                    let moved = live.top != initial.top || live.selected != initial.selected
                    feed = batch
                    render(preserving: moved ? live : saved)
                }
                restore = nil
                refreshTask = nil
                updateBoundary()
            } catch {
                guard let self, token == generation, !Task.isCancelled else { return }
                refreshTask = nil
                failed = true
                render(preserving: place())
            }
        }
    }

    private var pending: [HistoryHandoff] {
        var seen = Set<String>()
        return (feed.pending + transient).filter { $0.status == .needsYou && seen.insert($0.id).inserted }
            .sorted { ($0.requestedAt, $0.id) < ($1.requestedAt, $1.id) }
    }

    private func updateBoundary() {
        guard active, refreshTask == nil, !failed, feed.more, !rows.isEmpty else {
            boundary.update(id: nil) {}
            return
        }
        // The marker belongs to the document, independent of AppKit's cell reuse.
        boundary.frame = NSRect(x: 0, y: table.rect(ofRow: rows.count - 1).minY, width: 1, height: 1)
        boundary.update(id: generation) { [weak self] in self?.request(extend: true) }
    }

    // spec[impl ui.empty.next-action]
    private func render(preserving place: Place?) {
        selection = nil
        rows = []
        if let welcome {
            let empty = !failed && screen == .timeline && source == nil && pending.isEmpty && feed.entries.isEmpty
            if welcome.isHidden == empty {
                welcome.isHidden = !empty
                welcome.workspace?.refresh()
            }
            header.isHidden = empty
            scroll.isHidden = empty
            if empty {
                table.reloadData()
                return
            }
        }
        if screen == .timeline, !pending.isEmpty {
            rows.append(.section("Needs you"))
            rows += pending.map(Row.request)
        }
        if failed && feed.entries.isEmpty {
            rows.append(.retry)
        } else if feed.entries.isEmpty {
            if source != nil {
                rows += [.note("No history for this visitor."), .clearFilter]
            } else {
                switch screen {
                case .timeline: rows.append(.address)
                case .session: rows.append(.note("No recorded pages in this session."))
                case .results(let query):
                    rows += [.section("No matching pages"), .note("Try a site, page title, or session description.")]
                    if let url = BrowserOmnibar.webSearch(query) { rows.append(.search(query, url)) }
                }
            }
        } else {
            switch screen {
            case .results(let query): rows.append(.section("Results for “\(query)”"))
            case .session(let id):
                if let first = feed.entries.first?.page {
                    let context = feed.context[id]
                    let owner = Self.visitor(first.source, profile: first.profile)
                    if let heading = first.reason ?? context?.title { rows.append(.section(heading)) }
                    let details = [owner, context?.project, context?.title == first.reason || first.reason == nil ? nil : context?.title,
                                   context?.sessionID ?? first.agentSessionID].compactMap { $0 }
                    rows.append(.note(details.joined(separator: "  ·  ")))
                }
            case .timeline: break
            }
            addEntries(from: 0)
        }
        if let selected = place?.selected {
            selection = rows.firstIndex { identity($0) == selected }
        }
        table.reloadData()
        table.scrollTo(restoredTop(place))
        table.layoutSubtreeIfNeeded()
        updateBoundary()
    }

    private func restoredTop(_ place: Place?) -> CGFloat {
        // Back follows the opened session even if a new visit moved it
        // ahead of its neighbours. Passive updates keep the reading position.
        if let opened = place?.opened, let selection, place?.selected == .entry(opened.id) {
            let rect = table.rect(ofRow: selection)
            let inset = max(rect.height - scroll.contentSize.height, min(opened.inset, 0))
            return rect.minY + inset
        }
        let positions = (place?.anchors ?? []).compactMap { anchor -> CGFloat? in
            guard let index = rows.firstIndex(where: {
                if case .page(let offset) = $0 { return feed.entries[offset].id == anchor.id }
                return false
            }) else { return nil }
            return table.rect(ofRow: index).minY + anchor.inset
        }.sorted()
        return positions.isEmpty ? (place?.top ?? 0) : positions[positions.count / 2]
    }

    private func appendRows(from start: Int) {
        let last = rows.count - 1
        guard last >= 0 else { render(preserving: nil); return }
        table.beginUpdates()
        rows.removeLast()
        table.removeRows(at: IndexSet(integer: last), withAnimation: [])
        addEntries(from: start)
        table.insertRows(at: IndexSet(integersIn: last..<rows.count), withAnimation: [])
        table.endUpdates()
        if selection == last { select(last, direction: 1) }
    }

    private func addEntries(from start: Int) {
        var previous: Date?
        if start > 0, case .session(let summary) = feed.entries[start - 1] { previous = summary.lastActivity }
        for offset in start..<feed.entries.count {
            if case .session(let summary) = feed.entries[offset] {
                let date = summary.lastActivity
                if previous.map({ Calendar.current.isDate($0, inSameDayAs: date) }) != true {
                    rows.append(.section(Self.day(date)))
                }
                previous = date
            }
            rows.append(.page(offset))
        }
        if failed { rows.append(.retry) }
        else if feed.more { rows.append(.more) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .section: return 32
        case .note: return 30
        case .more, .clearFilter: return BrowserListRow.compactHeight
        case .page(let index):
            let entry = feed.entries[index]
            if case .session = screen {
                return Self.description(entry.page) == nil ? 54 : Self.detailedRowHeight
            }
            return (feed.context[entry.sessionID]?.project != nil || purpose(entry) != nil) ? Self.detailedRowHeight : 54
        default: return 54
        }
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let model = rows[row]
        let identifier: NSUserInterfaceItemIdentifier
        switch model {
        case .page: identifier = .init("history-page")
        case .section: identifier = .init("history-section")
        case .note: identifier = .init("history-note")
        default: identifier = .init("history-action")
        }
        let cell = (table.makeView(withIdentifier: identifier, owner: self) as? BrowserTableCell) ?? BrowserTableCell(frame: .zero)
        cell.identifier = identifier
        cell.margin = HistoryLayout.inset
        let action: () -> Void = { [weak self] in self?.activate(model) }
        switch model {
        case .section(let text):
            cell.setHeading(text)
        case .note(let text):
            let label = BrowserSurface.label(text, size: 12, color: BrowserSurface.muted)
            label.toolTip = text
            cell.content = label
        case .page(let offset):
            let button = cell.content as? HistoryPageButton ?? HistoryPageButton(activate: {})
            bind(button, to: feed.entries[offset], at: row)
            cell.content = button
        case .request(let handoff):
            let subtitle = "\(handoff.profile) · Requested \(Self.timestamp(handoff.requestedAt))"
            cell.content = BrowserListRow(icon: "hand.raised", title: handoff.message, subtitle: subtitle, trailing: "Open",
                                          accent: true, activate: action)
        case .address:
            cell.content = BrowserListRow(icon: "globe", title: "Enter a web address",
                                          subtitle: "Return to history with ⌘Y.", trailing: "⌘L", activate: action)
        case .search(let query, _):
            cell.content = BrowserListRow(icon: "magnifyingglass", title: "Search DuckDuckGo", subtitle: query, activate: action)
        case .clearFilter:
            cell.content = BrowserListRow(icon: "line.3.horizontal.decrease", title: "Show all history", compact: true, activate: action)
        case .more:
            cell.content = BrowserListRow(icon: "arrow.down", title: "Load more", compact: true, activate: action)
        case .retry:
            cell.content = BrowserListRow(icon: "arrow.clockwise", title: "Couldn’t read browsing history", subtitle: "Try again", activate: action)
        }
        (cell.content as? BrowserListRow)?.selected = selection == row
        return cell
    }

    private func purpose(_ entry: Entry) -> String? {
        let reason: String?
        switch entry {
        case .session(let summary): reason = summary.session.reason
        case .visit(let visit): reason = visit.reason
        }
        return reason?.nonEmpty ?? feed.context[entry.sessionID]?.title?.nonEmpty
    }

    private func bind(_ button: HistoryPageButton, to entry: Entry, at row: Int) {
        let visit = entry.page
        let url = visit.flatMap { URL(string: $0.url) }
        let host = url?.host
        let title = visit.map(Self.displayTitle) ?? purpose(entry) ?? "Browser session"
        var address = visit?.url ?? "No recorded pages"
        if let url, let host {
            let port = url.port.map { ":\($0)" } ?? ""
            let path = url.path(percentEncoded: true)
            address = (url.scheme == "http" ? "http://" : "") + host + port + (path == "/" ? "" : path)
        }
        let source: String?
        let time: String
        let project: String?
        let detail: String?
        switch entry {
        case .session(let summary):
            source = Self.visitor(summary.session.source, profile: summary.session.profile)
            if summary.visitCount > 1 { address += "  ·  \(summary.visitCount) visits" }
            time = Self.time(summary.lastActivity)
            project = feed.context[summary.id]?.project
            let reason = purpose(entry)
            detail = reason == title ? nil : reason
        case .visit(let page):
            time = Self.timestamp(page.visitedAt)
            if case .session = screen {
                source = nil
                project = nil
                detail = Self.description(page)
            } else {
                source = Self.visitor(page.source, profile: page.profile)
                project = feed.context[page.sessionID]?.project
                detail = purpose(entry)
            }
        }
        let icon = feed.icons.isEmpty ? nil : visit.flatMap(HistoryIcon.Scope.init).flatMap { feed.icons[$0] }
        button.update(title: title, location: address, source: source, host: host, icon: icon, project: project,
                      detail: detail, timestamp: time, session: screen == .timeline) { [weak self] in self?.open(entry, at: row) }
    }

    private func activate(_ row: Row) {
        switch row {
        case .request(let item): focusHandoff(item)
        case .page(let offset):
            if let selection { open(feed.entries[offset], at: selection) }
        case .address: focusAddress()
        case .search(_, let url): openURL(url)
        case .clearFilter: filter(nil)
        case .more: request(extend: true)
        case .retry: refresh()
        case .section, .note: break
        }
    }

    private func open(_ entry: Entry, at row: Int) {
        guard active, rows.indices.contains(row), identity(rows[row]) == .entry(entry.id) else { return }
        if selection != row { select(row, direction: 1, reveal: false) }
        // Both destinations pause this view synchronously. A rejected URL
        // must not affect a later visit to History.
        opening = (entry.id, scroll.documentVisibleRect.minY - table.rect(ofRow: row).minY)
        defer { opening = nil }
        switch entry {
        case .session(let item): showSession(item.id)
        case .visit(let item):
            if let url = URL(string: item.url) { openURL(url) }
        }
    }

    private func select(_ start: Int, direction: Int, reveal: Bool = true) {
        var index = start
        while rows.indices.contains(index), !rows[index].actionable { index += direction }
        guard rows.indices.contains(index) else { return }
        if let selection { button(at: selection)?.selected = false }
        selection = index
        if reveal { table.scrollRowToVisible(index) }
        button(at: index)?.selected = true
        NSAccessibility.post(element: table, notification: .selectedRowsChanged)
    }

    private func page(_ direction: Int) {
        // Date headings and visit details have different heights. Move by a
        // fixed distance in either direction, with one full entry of overlap.
        let before = scroll.documentVisibleRect
        let offset = selection.map { table.rect(ofRow: $0).midY - before.minY } ?? 0
        let overlap = min(Self.detailedRowHeight, before.height / 2)
        table.scrollTo(before.minY + CGFloat(direction) * max(1, floor(before.height - overlap)))
        let after = scroll.documentVisibleRect
        if after.minY == before.minY {
            select(direction > 0 ? rows.count - 1 : 0, direction: -direction)
            return
        }
        // Keep keyboard focus near the same screen position. Revealing the
        // row again would shift the clip and make Page Up miss its old place.
        guard let visible = Range(table.rows(in: after)) else { return }
        let options = visible.filter { rows.indices.contains($0) && rows[$0].actionable }
        let whole = options.filter {
            let rect = table.rect(ofRow: $0)
            return rect.minY >= after.minY && rect.maxY <= after.maxY
        }
        let target = after.minY + offset
        if let index = (whole.isEmpty ? options : whole).min(by: {
            abs(table.rect(ofRow: $0).midY - target) < abs(table.rect(ofRow: $1).midY - target)
        }) {
            select(index, direction: direction, reveal: false)
        }
    }

    private func button(at row: Int) -> BrowserListRow? {
        guard rows.indices.contains(row),
              let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? BrowserTableCell else { return nil }
        return cell.content as? BrowserListRow
    }

    func navigate(keyCode: UInt16) -> Bool {
        guard active, !rows.isEmpty else { return false }
        let visible = table.rows(in: scroll.documentVisibleRect)
        let top = max(0, visible.location)
        let bottom = max(0, NSMaxRange(visible) - 1)
        if let selection, !NSLocationInRange(selection, visible) {
            button(at: selection)?.selected = false
            self.selection = nil
        }
        switch keyCode {
        case 125: select(selection.map { $0 + 1 } ?? top, direction: 1)
        case 126: select(selection.map { $0 - 1 } ?? bottom, direction: -1)
        case 121, 49: page(1)
        case 116: page(-1)
        case 115: select(0, direction: 1); table.scrollTo(0)
        case 119: select(rows.count - 1, direction: -1)
        case 36, 76:
            guard let selection, rows.indices.contains(selection) else { return false }
            activate(rows[selection])
        case 53:
            guard let selection else { return false }
            button(at: selection)?.selected = false
            self.selection = nil
        default: return false
        }
        if [125, 126, 121, 49, 116, 115, 119].contains(keyCode), window?.firstResponder !== table {
            window?.makeFirstResponder(table)
        }
        return true
    }

    static func displayTitle(_ visit: HistoryVisit) -> String {
        visit.metadata["og:title"]?.nonEmpty ?? visit.title.nonEmpty ?? URL(string: visit.url)?.host ?? visit.url
    }
    private static func description(_ visit: HistoryVisit?) -> String? {
        visit?.metadata["og:description"]?.nonEmpty ?? visit?.metadata["description"]?.nonEmpty
    }
    private static func visitor(_ source: HistorySource, profile: String) -> String {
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

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
