// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporViewport
import VaporBrowserCore

/// The profile list can overlay a compact page, but never takes width
/// away from a sign-in form or its handoff actions below their minimum.
/// spec[impl ui.design.shared-language]
@MainActor
final class WorkspaceChrome: NSView {
    private final class Strip: NSView {
        override var isFlipped: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    override var isFlipped: Bool { true }
    weak var workspace: BrowserWorkspace?
    let stage = NSView()
    let sidebar = NSView()
    private let bar = Strip()
    private let profiles = BrowserSurface.scrollView()
    private let entries = Strip()
    private let tabs = BrowserSurface.scrollView()
    private let strip = Strip()
    private let rule = NSView()
    private let heading = BrowserSurface.label("Profiles", size: 11, weight: .medium, color: BrowserSurface.muted, mono: true)
    private let toggle = BrowserActionButton(title: "Toggle sidebar", symbol: "sidebar.left")
    private let add = BrowserActionButton(title: "New tab", symbol: "plus")
    private let close = BrowserActionButton(title: "Close tab", symbol: "xmark")
    private let address = NSView()
    let origin = BrowserSurface.label("", size: 12, color: BrowserSurface.muted, mono: true)
    private lazy var history = BrowserListRow(icon: "clock.arrow.circlepath", title: "History", compact: true) {
        [weak self] in self?.workspace?.library(settings: false)
    }
    private lazy var settings = BrowserListRow(icon: "gearshape", title: "Settings", compact: true) {
        [weak self] in self?.workspace?.library(settings: true)
    }
    private lazy var access = BrowserListRow(icon: "link", title: "Connect agents", compact: true) {
        [weak self] in self?.workspace?.allowAgents?()
    }
    private(set) var rows: [BrowserListRow] = []
    private(set) var buttons: [BrowserListRow] = []
    private(set) var systemRow: BrowserListRow?
    private var expanded = false
    private var selectedProfile: BrowserWorkspace.Profile?
    private(set) var iconButtons: [Int: BrowserActionButton] = [:]
    private var systemIndex: Int?
    private struct ProfileRow: Equatable {
        let profile: BrowserWorkspace.Profile
        let count: Int
        let pending: Bool
        let badge: ProfileBadges.Badge?
    }
    private var displayedProfiles: [ProfileRow] = []
    private var tabButtons: [ObjectIdentifier: BrowserListRow] = [:]
    private var selectedIndex: Int?
    private var reveal = false
    var showsSidebar: Bool { !sidebar.isHidden }

    override init(frame: NSRect) {
        super.init(frame: frame)
        BrowserSurface.layer(self, color: BrowserSurface.chrome)
        BrowserSurface.layer(stage, color: BrowserSurface.panel)
        BrowserSurface.layer(sidebar, color: BrowserSurface.chrome)
        BrowserSurface.layer(bar, color: BrowserSurface.chrome)
        BrowserSurface.layer(rule, color: BrowserSurface.rule)
        for view in [strip, entries] { BrowserSurface.layer(view) }
        stage.frame = bounds
        stage.autoresizesSubviews = false
        addSubview(stage)
        BrowserSurface.layer(address, color: BrowserSurface.field, radius: 8)
        address.layer?.borderWidth = 1
        address.layer?.borderColor = BrowserSurface.rule.cgColor
        address.addSubview(origin)
        addSubview(address)
        addSubview(bar)
        addSubview(sidebar)
        addSubview(rule)
        toggle.setFrameSize(toggle.intrinsicContentSize)
        toggle.translatesAutoresizingMaskIntoConstraints = true
        for row in [history, settings, access] { row.frame.size = NSSize(width: 188, height: 40) }
        addSubview(toggle)
        for view in [heading, profiles, history, settings, access] { sidebar.addSubview(view) }
        for view in [tabs, add, close] { bar.addSubview(view) }
        for (button, selector) in [(toggle, #selector(toggleSidebar)), (add, #selector(newTab)), (close, #selector(closeTab))] {
            button.target = self
            button.action = selector
        }
        NSLayoutConstraint.activate([
            add.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            close.trailingAnchor.constraint(equalTo: add.leadingAnchor, constant: -2),
            add.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            close.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            add.heightAnchor.constraint(equalToConstant: 32),
            close.heightAnchor.constraint(equalToConstant: 32),
        ])
        profiles.documentView = entries
        tabs.documentView = strip
        tabs.hasVerticalScroller = false
        tabs.hasHorizontalScroller = true
        origin.alignment = .center
        origin.lineBreakMode = .byTruncatingTail
        origin.isSelectable = true
        origin.setAccessibilityLabel("Page address")
        toggle.toolTip = "Toggle sidebar (⌥⌘S)"
        add.toolTip = "New tab (⌘T)"
        close.toolTip = "Close tab (⌘W)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggleSidebar() { workspace?.toggleSidebar() }
    @objc private func newTab() { workspace?.newTab(in: workspace?.selected?.profile ?? .personal) }
    @objc private func closeTab() { workspace?.closeCurrent() }

    @objc private func editIcon(_ sender: BrowserActionButton) {
        guard let workspace, workspace.canSwitch, iconButtons[sender.tag] === sender else { return }
        ProfileIconPicker.show(in: workspace, profile: displayedProfiles[sender.tag].profile)
    }

    func updateIcon(for profile: BrowserWorkspace.Profile) {
        guard let index = displayedProfiles.firstIndex(where: { $0.profile == profile }),
              let button = iconButtons[index] else { return }
        workspace?.badges.display(profile, on: button)
    }

    static func addressText(_ url: URL?) -> String {
        guard let url else { return "" }
        if url.isFileURL { return "Local file" }
        if url.absoluteString == "about:blank" { return "about:blank" }
        return BrowserHistoryPrivacy.location(url) ?? (try? LearnedWorkflow.origin(of: url)) ?? ""
    }

    func update(rows profiles: [BrowserWorkspace.Profile], tabs: [BrowserWorkspace.Tab],
                selected: BrowserWorkspace.Tab?, access showAccess: Bool) {
        access.isHidden = !showAccess
        history.selected = selected?.desktop?.showingHistory == true && selected?.desktop?.home.welcome?.isHidden != false
        settings.selected = selected?.desktop?.showingSettings == true
        let counts = Dictionary(grouping: tabs, by: \.profile)
        if selectedProfile != selected?.profile, selected?.profile.provider != nil { expanded = true }
        selectedProfile = selected?.profile
        let regular = profiles.filter { $0.provider == nil }
        let system = profiles.filter { $0.provider != nil }
        let items = (regular + system).map { profile in
            let members = counts[profile] ?? []
            return ProfileRow(profile: profile, count: members.count,
                pending: members.contains { $0.handoff?.isActive == true },
                badge: workspace?.badges.badge(for: profile))
        }
        let changed = items != displayedProfiles || rows.count != regular.count + (expanded ? system.count : 0)
        if changed {
            displayedProfiles = items
            rows.forEach { $0.removeFromSuperview() }
            iconButtons.values.forEach { $0.removeFromSuperview() }
            iconButtons.removeAll()
            systemRow?.removeFromSuperview()
            systemRow = nil
            systemIndex = system.isEmpty ? nil : regular.count
            if !system.isEmpty {
                let waiting = items.dropFirst(regular.count).contains(where: \.pending) && !expanded
                let section = BrowserListRow(icon: expanded ? "chevron.down" : "chevron.right",
                    title: "System profiles", trailing: waiting ? nil : String(system.count), compact: true) { [weak self] in
                    guard let self else { return }
                    expanded.toggle()
                    workspace?.refresh()
                }
                section.setAccessibilityExpanded(expanded)
                section.showAttention(waiting)
                if waiting { section.setAccessibilityLabel("System profiles, Needs you") }
                section.frame.size = NSSize(width: 188, height: 40)
                entries.addSubview(section)
                systemRow = section
            }
            rows = items.prefix(expanded ? items.count : regular.count).enumerated().map { index, item in
                let row = BrowserListRow(icon: "clock", title: item.profile.displayName,
                    trailing: item.count > 0 && !item.pending ? String(item.count) : nil, compact: true) {
                    [weak self] in self?.workspace?.choose(item.profile)
                }
                row.frame.size = NSSize(width: 188, height: 40)
                row.showAttention(item.pending)
                if item.pending { row.setAccessibilityLabel(item.profile.displayName + ", Needs you") }
                entries.addSubview(row)
                if let provider = item.profile.provider, let mark = ProfileBadges.marks[provider] {
                    row.setGlyph(mark, tint: nil)
                } else if item.badge != nil {
                    let change = BrowserActionButton(title: "Change icon for " + item.profile.displayName, symbol: "globe")
                    change.target = self
                    change.action = #selector(editIcon(_:))
                    change.tag = index
                    change.frame.size = NSSize(width: 32, height: 32)
                    change.translatesAutoresizingMaskIntoConstraints = true
                    workspace?.badges.display(item.profile, on: change)
                    row.setGlyph(nil, tint: nil)
                    iconButtons[index] = change
                    entries.addSubview(change)
                }
                return row
            }
        }
        for (row, item) in zip(rows, items) { row.selected = item.profile == selected?.profile }
        systemRow?.selected = !expanded && selected?.profile.provider != nil

        // Title and address changes must leave the target under the pointer
        // and preserve the keyboard focus and scroll position of other tabs.
        var previous = tabButtons
        tabButtons.removeAll(keepingCapacity: true)
        buttons = tabs.map { tab in
            let key = ObjectIdentifier(tab)
            let button = previous.removeValue(forKey: key)
                ?? BrowserListRow(icon: "globe", title: "", compact: true) { [weak self, weak tab] in
                    guard let workspace = self?.workspace, let tab, tab.workspace === workspace else { return }
                    workspace.present(tab)
                }
            let waiting = tab.handoff?.isActive == true
            button.updateLabels(icon: "globe", title: tab.label, subtitle: nil)
            if let host = tab.address?.host {
                button.setSiteTile(.init(icon: tab.favicon, host: host))
            }
            button.showAttention(waiting)
            button.selected = tab === selected
            let detail = "\(tab.profile.displayName) · \(tab.label)" + (waiting ? " · Needs you" : "")
            button.setAccessibilityLabel(detail)
            button.toolTip = detail
            if button.superview == nil {
                button.frame.size = NSSize(width: 144, height: 40)
                strip.addSubview(button)
            }
            tabButtons[key] = button
            return button
        }
        for button in previous.values { button.removeFromSuperview() }
        origin.isHidden = selected?.handoff == nil
        address.isHidden = origin.isHidden
        let text = Self.addressText(selected?.address)
        if origin.stringValue != text {
            origin.stringValue = text
            origin.toolTip = text
        }
        let index = tabs.firstIndex { $0 === selected }
        reveal = reveal || changed || selectedIndex != index
        selectedIndex = index
        // The manual frames must be in place before AppKit measures
        // constraints inside the rows, even on the first layout pass.
        arrange()
    }

    override func layout() {
        super.layout()
        arrange()
    }

    private func arrange() {
        guard let workspace, let window else { return }
        let metrics = VaporWindowChrome.metrics(in: window)
        let height = max(44, metrics.height)
        let width = bounds.width
        let inset = window.styleMask.contains(.fullScreen) ? 10 : metrics.buttonsInset
        let side: CGFloat = 204
        sidebar.isHidden = !workspace.sidebarVisible(width: width)
        rule.isHidden = sidebar.isHidden
        let offset = showsSidebar && width >= 800 ? side : 0
        let start = max(offset, inset + 42)
        bar.frame = NSRect(x: 0, y: 0, width: width, height: height)
        toggle.frame = NSRect(x: showsSidebar ? side - 41 : inset, y: (height - 32) / 2, width: 32, height: 32)
        sidebar.frame = NSRect(x: 0, y: 0, width: side, height: bounds.height)
        rule.frame = NSRect(x: side - 1, y: 0, width: 1, height: bounds.height)
        heading.frame = NSRect(x: 18, y: bounds.height - height - 26, width: side - 30, height: 20)
        settings.frame = NSRect(x: 8, y: 8, width: side - 16, height: 40)
        history.frame = settings.frame.offsetBy(dx: 0, dy: 40)
        access.frame = history.frame.offsetBy(dx: 0, dy: 40)
        let bottom = (access.isHidden ? history : access).frame.maxY + 8
        profiles.frame = NSRect(x: 8, y: bottom, width: side - 16, height: max(0, heading.frame.minY - bottom - 4))
        let count = rows.count + (systemIndex == nil ? 0 : 1)
        entries.frame.size = NSSize(width: profiles.frame.width, height: CGFloat(count) * 40)
        func rowFrame(_ index: Int) -> NSRect {
            NSRect(x: 0, y: CGFloat(index) * 40, width: entries.bounds.width, height: 40)
        }
        if let systemIndex { systemRow?.frame = rowFrame(systemIndex) }
        for (i, row) in rows.enumerated() {
            row.frame = rowFrame(i >= (systemIndex ?? rows.count) ? i + 1 : i)
            iconButtons[i]?.frame = NSRect(x: 4, y: row.frame.minY + 4, width: 32, height: 32)
        }
        let actionsWidth = add.intrinsicContentSize.width + close.intrinsicContentSize.width + 10
        tabs.frame = NSRect(x: start + 4, y: (height - 40) / 2, width: max(0, width - actionsWidth - start - 8), height: 40)
        let itemWidth = min(222, max(144, floor(tabs.contentSize.width / CGFloat(max(1, buttons.count)))))
        strip.frame.size = NSSize(width: max(tabs.contentSize.width, CGFloat(buttons.count) * itemWidth), height: 40)
        for (i, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(i) * itemWidth, y: 0, width: itemWidth - 3, height: 40)
        }
        if reveal {
            reveal = false
            if let selectedIndex { strip.scrollToVisible(buttons[selectedIndex].frame) }
            if let row = rows.first(where: { $0.selected }) { entries.scrollToVisible(row.frame) }
        }
        let addressHeight: CGFloat = origin.isHidden ? 0 : 38
        address.frame = NSRect(x: offset + 10, y: height + 1, width: max(0, width - offset - 20), height: 30)
        origin.frame = NSRect(x: 12, y: 7, width: max(0, address.bounds.width - 24), height: 16)
        let top = height + addressHeight
        stage.frame = NSRect(x: offset, y: top, width: width - offset, height: max(0, bounds.height - top))
        if let page = stage.subviews.first { page.frame = stage.bounds }
    }
}
