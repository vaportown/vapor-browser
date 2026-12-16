// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit

/// WebKit returns a whole inventory. Let the same table used by History
/// materialize just the visible controls, including for long profile lists.
@MainActor
final class CookieList: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let table = BrowserTable(frame: .zero)
    private let scroll = BrowserSurface.scrollView()
    private var cookies: [CookieItem] = []
    private var scopes: [CookieScope] = []
    private var selectedScope: CookieScope?
    private var anchor: (key: CookieKey, inset: CGFloat, top: CGFloat)?
    var open: (CookieKey) -> Void = { _ in }
    var choose: (CookieScope) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        BrowserSurface.layer(self)
        addSubview(scroll)
        table.install(in: scroll, label: "Cookies", owner: self)
        table.rowHeight = 54
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        table.fitWidth()
    }

    func remember() {
        guard !cookies.isEmpty, !isHidden else { return }
        let top = scroll.documentVisibleRect.minY
        let index = table.row(at: NSPoint(x: 1, y: top + 1))
        if cookies.indices.contains(index) {
            anchor = (cookies[index].key, top - table.rect(ofRow: index).minY, top)
        }
    }

    func reset() {
        anchor = nil
        table.scrollTo(0)
    }

    func display(scopes: [CookieScope], selected: CookieScope) {
        remember()
        selectedScope = selected
        self.scopes = scopes
        cookies = []
        table.setAccessibilityLabel("Choose a cookie store")
        table.reloadData()
        table.scrollTo(0)
        table.layoutSubtreeIfNeeded()
    }

    func display(cookies: [CookieItem]) {
        remember()
        self.cookies = cookies
        selectedScope = nil
        scopes = []
        table.setAccessibilityLabel("Cookies")
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        if let anchor, anchor.top > 0 {
            let index = cookies.firstIndex { $0.key == anchor.key }
            table.scrollTo(index.map { table.rect(ofRow: $0).minY + anchor.inset } ?? anchor.top)
        } else { table.scrollTo(0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { selectedScope == nil ? cookies.count : scopes.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier(selectedScope == nil ? "cookie" : "store")
        let cell = (table.makeView(withIdentifier: id, owner: self) as? BrowserTableCell) ?? BrowserTableCell(frame: .zero)
        cell.identifier = id
        if let selectedScope {
            let scope = scopes[row]
            cell.content = BrowserListRow(icon: "person.crop.rectangle", title: scope.title,
                                          trailing: scope == selectedScope ? "Selected" : nil) { [weak self] in
                self?.choose(scope)
            }
        } else {
            let item = cookies[row]
            let attribution = CookieAttribution(item.key)
            let subtitle = [item.key.domain, attribution.vendor == item.key.host ? nil : attribution.vendor,
                            item.count > 1 ? "\(item.count) matching entries" : nil].compactMap { $0 }.joined(separator: "  ·  ")
            let open: () -> Void = { [weak self] in self?.open(item.key) }
            if let button = cell.content as? BrowserListRow {
                button.resetHover()
                button.updateLabels(icon: "circle.grid.2x2", title: item.key.name, subtitle: subtitle)
                button.activate = open
            } else {
                cell.content = BrowserListRow(icon: "circle.grid.2x2", title: item.key.name, subtitle: subtitle,
                                              trailing: "›", activate: open)
            }
        }
        return cell
    }
}
