// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporUITokens

/// The symbol grid scrolls on short screens. Cancel and the network
/// disclosure stay in view while the person chooses an icon.
@MainActor
final class ProfileIconPicker: NSView {
    private final class Grid: NSView { override var isFlipped: Bool { true } }
    private final class Panel: NSPanel {
        var offscreen = false
        override var canBecomeKey: Bool { !offscreen }
        override var canBecomeMain: Bool { false }
    }

    static func show(in workspace: BrowserWorkspace, profile: BrowserWorkspace.Profile) {
        let picker = ProfileIconPicker(workspace: workspace, profile: profile)
        let sheet = Panel(contentRect: picker.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        sheet.offscreen = workspace.window.offscreen
        sheet.appearance = workspace.window.appearance
        sheet.contentView = picker
        sheet.backgroundColor = BrowserSurface.chrome
        workspace.window.beginSheet(sheet) { [weak picker] _ in picker?.loading?.cancel() }
    }

    override var isFlipped: Bool { true }
    let domain = BrowserInputField(label: "Site domain", placeholder: "example.com", size: 12.5)
    private let status = BrowserSurface.label("", size: 11, color: BrowserSurface.muted)
    private weak var workspace: BrowserWorkspace?
    private let profile: BrowserWorkspace.Profile
    private var loading: Task<Void, Never>?
    let automatic = BrowserActionButton(title: "Automatic", variant: .filter, compact: true)
    private let site = BrowserActionButton(title: "Use site icon", compact: true)
    private(set) var symbols: [BrowserActionButton] = []

    init(workspace: BrowserWorkspace, profile: BrowserWorkspace.Profile) {
        self.workspace = workspace
        self.profile = profile
        let rows = min(8, max(1, floor((workspace.chrome.bounds.height - 236) / 40)))
        let height = rows * 40 + 192
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: height))
        BrowserSurface.layer(self, color: BrowserSurface.chrome)
        let title = BrowserSurface.label("Icon for " + profile.displayName, size: 14, weight: .medium)
        title.frame = NSRect(x: 20, y: 17, width: 320, height: 21)
        title.toolTip = title.stringValue
        addSubview(title)

        let scroll = BrowserSurface.scrollView()
        scroll.frame = NSRect(x: 20, y: 48, width: 320, height: rows * 40)
        let grid = Grid(frame: NSRect(x: 0, y: 0, width: 320, height: 320))
        BrowserSurface.layer(grid)
        let badge = workspace.badges.badge(for: profile)
        for (index, item) in VaporBadgeGlyph.all.enumerated() {
            let button = BrowserActionButton(title: item.id.capitalized, symbol: item.symbol)
            button.tag = index
            button.target = self
            button.action = #selector(pick(_:))
            button.translatesAutoresizingMaskIntoConstraints = true
            button.frame = NSRect(x: (index % 8) * 40 + 4, y: (index / 8) * 40 + 4, width: 32, height: 32)
            button.selected = badge?.choice == item.id
            button.contentTintColor = badge?.tint
            grid.addSubview(button)
            symbols.append(button)
        }
        scroll.documentView = grid
        addSubview(scroll)

        domain.frame = NSRect(x: 20, y: height - 132, width: 194, height: 30)
        domain.target = self
        domain.action = #selector(chooseSite)
        if let choice = badge?.choice, choice.hasPrefix("favicon:") {
            domain.stringValue = String(choice.dropFirst("favicon:".count))
        }
        addSubview(domain)
        let disclosure = BrowserSurface.label("“Use site icon” sends this domain to Google.", size: 11, color: BrowserSurface.muted)
        disclosure.frame = NSRect(x: 20, y: height - 98, width: 320, height: 18)
        addSubview(disclosure)
        status.frame = NSRect(x: 20, y: height - 80, width: 320, height: 27)
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byWordWrapping
        addSubview(status)
        func place(_ button: BrowserActionButton, _ action: Selector, x: CGFloat, y: CGFloat, width: CGFloat) {
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = true
            button.frame = NSRect(x: x, y: y, width: width, height: 30)
            addSubview(button)
        }
        place(site, #selector(chooseSite), x: 222, y: height - 132, width: 118)
        automatic.selected = badge?.choice == "auto"
        place(automatic, #selector(resetIcon), x: 20, y: height - 48, width: 110)
        let cancel = BrowserActionButton(title: "Cancel", compact: true)
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        place(cancel, #selector(dismiss), x: 262, y: height - 48, width: 78)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func pick(_ button: BrowserActionButton) { apply(VaporBadgeGlyph.all[button.tag].id) }
    @objc private func resetIcon() { apply("auto") }
    @objc private func chooseSite() {
        apply("favicon:" + domain.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @objc private func dismiss() {
        loading?.cancel()
        if let window { window.sheetParent?.endSheet(window) }
    }

    private func apply(_ icon: String) {
        loading?.cancel()
        site.isEnabled = false
        status.textColor = BrowserSurface.muted
        status.stringValue = icon.hasPrefix("favicon:") ? "Requesting the site icon from Google…" : ""
        loading = Task { [weak self] in
            guard let self, let workspace, !Task.isCancelled else { return }
            do {
                try await workspace.setIcon(icon, for: profile)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                site.isEnabled = true
                status.textColor = BrowserSurface.warning
                status.stringValue = error.localizedDescription
                status.toolTip = status.stringValue
            }
        }
    }
}
