// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import SwiftUI
import VaporUI

/// Bridges Vapor's shared theme into layer-backed AppKit surfaces.
@MainActor
enum BrowserSurface {
    static let panel = NSColor(VaporTheme.panelBg)
    static let field = NSColor(VaporTheme.fieldBg)
    static let raised = NSColor(VaporTheme.menuBg)
    static let ink = NSColor(VaporTheme.ink)
    static let muted = NSColor(VaporTheme.inkMuted)
    static let rule = NSColor(VaporTheme.rule)
    static let hover = NSColor(VaporTheme.rowHover)
    static let selected = NSColor(VaporTheme.tabActiveBg)
    static let tint = NSColor(VaporTheme.accent)

    static func layer(_ view: NSView, color: NSColor? = nil, radius: CGFloat = 0) {
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .onSetNeedsDisplay
        if let color { view.layer?.backgroundColor = color.cgColor }
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
    }

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor = ink, mono: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    static func scrollView() -> NSScrollView {
        let scroll = NSScrollView()
        let clip = BrowserFlippedClip()
        layer(scroll)
        layer(clip)
        clip.drawsBackground = false
        scroll.contentView = clip
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScroller = BrowserOverlayScroller()
        scroll.horizontalScrollElasticity = .none
        return scroll
    }
}

private final class BrowserFlippedClip: NSClipView {
    override var isFlipped: Bool { true }
}

private final class BrowserOverlayScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func draw(_ dirtyRect: NSRect) { drawKnob() }
    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let thumb = NSRect(x: knob.midX - 2, y: knob.minY + 2, width: 4, height: max(1, knob.height - 4))
        NSColor(white: 0.8, alpha: 0.38).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: 2, yRadius: 2).fill()
    }
}

/// A keyboard- and VoiceOver-operable matte row shared by history, handoffs and suggestions.
@MainActor
final class BrowserListRow: NSButton {
    var activate: () -> Void
    var selected = false { didSet { updateSurface() } }
    private var hovered = false
    private var tracking: NSTrackingArea?
    override var isHighlighted: Bool { didSet { updateSurface() } }

    init(icon: String, title: String, subtitle: String? = nil, trailing: String? = nil,
         accent: Bool = false, compact: Bool = false, description: String? = nil, activate: @escaping () -> Void) {
        self.activate = activate
        super.init(frame: .zero)
        setButtonType(.momentaryChange)
        isBordered = false
        focusRingType = .none
        BrowserSurface.layer(self, radius: 6)
        self.title = ""
        target = self
        action = #selector(performAction)
        toolTip = [title, subtitle, description].compactMap { $0 }.joined(separator: "\n")
        setAccessibilityLabel([title, subtitle, description, trailing].compactMap { $0 }.joined(separator: ", "))
        let glyph = NSImageView(image: NSImage(systemSymbolName: icon, accessibilityDescription: nil) ?? NSImage())
        glyph.contentTintColor = accent ? BrowserSurface.tint : BrowserSurface.muted
        glyph.setAccessibilityElement(false)
        let leading = BrowserSurface.label(title, size: compact ? 13 : 14, weight: .medium)
        let lines = NSStackView(views: [leading])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 3
        if let subtitle, !subtitle.isEmpty {
            let secondary = BrowserSurface.label(subtitle, size: 11, color: BrowserSurface.muted, mono: true)
            lines.addArrangedSubview(secondary)
            secondary.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor).isActive = true
        }
        if let description {
            let detail = BrowserSurface.label(description, size: 12, color: BrowserSurface.muted)
            lines.addArrangedSubview(detail)
            detail.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor).isActive = true
        }
        leading.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor).isActive = true
        for view in [glyph as NSView, lines] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        if let trailing {
            let end = BrowserSurface.label(trailing, size: 11, color: BrowserSurface.muted, mono: true)
            end.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            end.setContentHuggingPriority(.required, for: .horizontal)
            end.translatesAutoresizingMaskIntoConstraints = false
            addSubview(end)
            NSLayoutConstraint.activate([
                end.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                end.centerYAnchor.constraint(equalTo: centerYAnchor),
                lines.trailingAnchor.constraint(equalTo: end.leadingAnchor, constant: -10),
            ])
        } else {
            lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).isActive = true
        }
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 20),
            lines.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 11),
            lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: description == nil ? (compact ? 40 : 54) : 70),
        ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func performAction() { activate() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInActiveApp], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; updateSurface() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateSurface() }
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { layer?.borderColor = BrowserSurface.muted.cgColor; layer?.borderWidth = 1 }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { layer?.borderWidth = 0 }
        return ok
    }
    private func updateSurface() {
        let color = selected || isHighlighted ? BrowserSurface.selected : hovered ? BrowserSurface.hover : .clear
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        layer?.backgroundColor = color.cgColor
        CATransaction.commit()
    }
}
