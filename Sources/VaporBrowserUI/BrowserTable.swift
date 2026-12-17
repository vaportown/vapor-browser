// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporViewport

/// A single, frameless column. Only rows in the viewport need AppKit views.
@MainActor
final class BrowserTable: NSTableView {
    private let column = NSTableColumn(identifier: .init("list"))
    var move: ((UInt16) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.option, .control, .shift, .command]).isEmpty,
           move?(event.keyCode) == true { return }
        super.keyDown(with: event)
    }

    func install(in scroll: NSScrollView, label: String, owner: NSTableViewDataSource & NSTableViewDelegate) {
        BrowserSurface.layer(self)
        style = .plain
        backgroundColor = .clear
        headerView = nil
        selectionHighlightStyle = .none
        focusRingType = .none
        intercellSpacing = .zero
        usesAutomaticRowHeights = false
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        autoresizingMask = [.width]
        setAccessibilityLabel(label)
        column.resizingMask = .autoresizingMask
        column.minWidth = 1
        addTableColumn(column)
        dataSource = owner
        delegate = owner
        scroll.documentView = self
        (scroll.contentView as? VaporGPUClipView)?.wheelTargetsViewport = true
    }

    func fitWidth() {
        guard let width = enclosingScrollView?.contentSize.width, width > 0 else { return }
        if abs(column.width - width) > 0.5 { column.width = width }
    }

    func scrollTo(_ y: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let limit = max(0, bounds.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: max(0, min(y, limit))))
        scroll.reflectScrolledClipView(clip)
    }
}

final class BrowserTableCell: NSTableCellView {
    var margin: (CGFloat) -> CGFloat = { _ in 0 }
    private let rule = NSView()
    var content: NSView? {
        didSet {
            guard content !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let content {
                if let row = content as? BrowserListRow, !(row is HistoryPageButton) {
                    row.frame = NSRect(x: 0, y: 0, width: max(bounds.width, 350), height: row.rowHeight)
                }
                addSubview(content)
            }
            needsLayout = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        BrowserSurface.layer(self)
        BrowserSurface.layer(rule, color: BrowserSurface.rule)
        rule.isHidden = true
        addSubview(rule)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setHeading(_ text: String) {
        let label = BrowserSurface.label(text, size: 12, weight: .semibold, color: BrowserSurface.muted, mono: true)
        label.setAccessibilityRoleDescription("heading")
        label.toolTip = text
        content = label
        rule.isHidden = false
    }

    override func layout() {
        super.layout()
        let inset = margin(bounds.width)
        let width = max(0, bounds.width - 2 * inset)
        if let label = content as? NSTextField {
            let w = min(width, BrowserSurface.textWidth(label))
            label.frame = NSRect(x: inset, y: floor((bounds.height - 17) / 2), width: w, height: 17)
            rule.frame = NSRect(x: inset + w + 9, y: floor(bounds.midY), width: max(0, width - w - 9), height: 1)
        } else {
            content?.frame = NSRect(x: inset, y: 0, width: width, height: bounds.height)
        }
    }
}
