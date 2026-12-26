// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit

/// Empty history in the browser window. A pending handoff or the first
/// recorded visit replaces this view with the session list.
/// spec[impl ui.empty.next-action]
@MainActor
final class BrowserWelcomeView: NSView {
    private let icon = NSImageView()
    private let heading = BrowserSurface.label("", size: 22, weight: .semibold)
    private let detail = BrowserSurface.label("", size: 14, color: BrowserSurface.muted)
    let action = BrowserActionButton(title: "Connect agents", variant: .inverted)
    private let address = BrowserActionButton(title: "Enter a web address")
    weak var workspace: BrowserWorkspace?
    var focusAddress: (() -> Void)?
    static let example = "Use Vapor Browser in Applications to open example.com in a temporary tab. Show me the page, wait for me to return it, then tell me the heading."

    override init(frame: NSRect) {
        super.init(frame: frame)
        BrowserSurface.layer(self, color: BrowserSurface.panel)
        icon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 42, weight: .light)
        icon.contentTintColor = BrowserSurface.tint
        icon.setAccessibilityElement(false)
        heading.alignment = .center
        detail.alignment = .center
        detail.maximumNumberOfLines = 3
        detail.cell?.wraps = true
        detail.lineBreakMode = .byWordWrapping
        for view in [icon, heading, detail, action, address] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        action.target = self
        action.action = #selector(start)
        address.target = self
        address.action = #selector(browse)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update() {
        let connect = workspace?.allowAgents != nil
        heading.stringValue = connect ? "Browse with your agent" : "Ask your agent to open a page"
        detail.stringValue = connect
            ? "Give your agent a separate profile. When a site needs you to sign in, you can take over the tab here."
            : "Copy a sample request into your agent’s chat. It will open a temporary tab for you to try."
        action.setLabel(connect ? "Connect agents" : "Copy request")
        needsLayout = true
    }

    @objc private func browse() { focusAddress?() }

    @objc private func start() {
        guard let workspace else { return }
        if let connect = workspace.allowAgents { connect(); return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(Self.example, forType: .string) { action.setLabel("Copied") }
    }

    override func layout() {
        super.layout()
        let compact = bounds.height < 260
        let short = bounds.height < 146
        heading.isHidden = short
        detail.isHidden = bounds.height < 102
        icon.isHidden = compact
        let middle = bounds.midX
        let bottom = max(4, (bounds.height - (compact ? 142 : 212)) / 2)
        let width = min(400, max(1, bounds.width - 36))
        let left = middle - width / 2
        let buttons = action.intrinsicContentSize.width + address.intrinsicContentSize.width + 12
        action.frame = NSRect(x: middle - buttons / 2, y: bottom, width: action.intrinsicContentSize.width, height: 34)
        address.frame = NSRect(x: action.frame.maxX + 12, y: bottom, width: address.intrinsicContentSize.width, height: 34)
        detail.frame = NSRect(x: left, y: bottom + 49, width: width, height: 54)
        heading.frame = NSRect(x: left, y: bottom + 111, width: width, height: 30)
        icon.frame = NSRect(x: middle - 28, y: bottom + 156, width: 56, height: 56)
    }
}
