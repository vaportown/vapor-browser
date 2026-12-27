// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporUITokens
import VaporViewport

/// Bridges Vapor's shared theme into layer-backed AppKit surfaces.
@MainActor
enum BrowserSurface {
    // spec[impl ui.surfaces.shared]
    private static func color(_ role: VaporColorRole) -> NSColor {
        let mode: VaporAppearance = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .darkContrast : .dark
        return NSColor(cgColor: role.color(in: mode).cgColor) ?? .labelColor
    }

    static let panel = color(.surfacePanel)
    static let field = color(.surfaceField)
    static let ink = color(.inkPrimary)
    static let muted = color(.inkSecondary).blended(withFraction: 0.3, of: ink) ?? ink
    static let rule = ink.withAlphaComponent(0.10)
    static let hover = panel.blended(withFraction: 0.065, of: ink) ?? field
    static let selected = panel.blended(withFraction: 0.105, of: ink) ?? field
    static let raised = field
    static let tint = color(.statusNeutral).blended(withFraction: 0.18, of: ink) ?? ink
    static let error = color(.statusError)
    static let warning = color(.statusWarning)
    static let chrome = NSColor(srgbRed: 30 / 255, green: 31 / 255, blue: 34 / 255, alpha: 1)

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

    static func textWidth(_ label: NSTextField) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: label.font ?? NSFont.systemFont(ofSize: 12)]
        return ceil((label.stringValue as NSString).size(withAttributes: attributes).width) + 8
    }

    static func scrollView() -> NSScrollView {
        BrowserScrollView(frame: .zero)
    }
}

private final class BrowserScrollView: VaporOverlayScrollView {
    override var indicatorInk: NSColor { BrowserSurface.ink }
}

/// Vertically centered, inset text cell for single-line Browser fields.
final class BrowserInputFieldCell: NSTextFieldCell {
    private static let inset: CGFloat = 9

    private func centered(_ rect: NSRect) -> NSRect {
        let font = self.font ?? NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let inner = rect.insetBy(dx: Self.inset, dy: 0)
        return NSRect(x: inner.minX, y: inner.minY + max(0, (inner.height - lineHeight) / 2),
                      width: inner.width, height: lineHeight)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        centered(super.drawingRect(forBounds: rect))
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                       delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: centered(rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                         delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: centered(rect), in: controlView, editor: textObj, delegate: delegate,
                     start: selStart, length: selLength)
    }
}

/// A padded field with the same focus and error treatment in links and filters.
@MainActor
final class BrowserInputField: NSTextField {
    override class var cellClass: AnyClass? {
        get { BrowserInputFieldCell.self }
        set { _ = newValue }
    }

    private let idleBorder = BrowserSurface.rule
    private let focusBorder = BrowserSurface.tint
    private let errorBorder = BrowserSurface.warning

    var isInvalid = false { didSet { updateBorder() } }
    private var isEditingNow = false { didSet { updateBorder() } }

    init(label: String, placeholder: String, size: CGFloat) {
        // A zero-size text field makes AppKit's own field layout compute an infinite inner frame.
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 30))
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        usesSingleLineMode = true
        lineBreakMode = .byTruncatingMiddle
        cell?.isScrollable = true
        cell?.wraps = false
        focusRingType = .none
        let inputFont = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        font = inputFont
        textColor = BrowserSurface.ink
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityLabel(label)
        placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: inputFont, .foregroundColor: BrowserSurface.muted]
        )
        BrowserSurface.layer(self, color: BrowserSurface.field, radius: 6)
        layer?.borderWidth = 1
        updateBorder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { isEditingNow = true }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        isEditingNow = false
    }

    private func updateBorder() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.borderColor = (isInvalid ? errorBorder : (isEditingNow ? focusBorder : idleBorder)).cgColor
        CATransaction.commit()
    }
}

/// A named action for the footer, review sheets, settings, and toolbar.
/// Only familiar toolbar actions use a symbol in place of the visible verb.
/// spec[impl ui.design.shared-language]
@MainActor
final class BrowserActionButton: NSButton {
    enum Variant { case inverted, secondary, accent, destructive, filter }
    let variant: Variant
    private let compact: Bool
    private let showsSymbol: Bool
    private var tracking: NSTrackingArea?
    private var focused = false
    private var hovered = false
    private var label = ""
    var selected = false {
        didSet {
            guard selected != oldValue else { return }
            setAccessibilitySelected(selected)
            setLabel(label)
            updateSurface()
        }
    }

    init(title: String, variant: Variant = .secondary, compact: Bool = false, symbol: String? = nil) {
        self.variant = variant
        self.compact = compact
        let glyph = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        self.showsSymbol = glyph != nil
        super.init(frame: .zero)
        setButtonType(.momentaryChange)
        isBordered = false
        focusRingType = .none
        translatesAutoresizingMaskIntoConstraints = false
        BrowserSurface.layer(self, radius: 5.5)
        if let glyph {
            self.title = ""
            image = glyph
            imagePosition = .imageOnly
            toolTip = title
            widthAnchor.constraint(equalToConstant: 32).isActive = true
        }
        setLabel(title)
        updateSurface()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLabel(_ title: String) {
        label = title
        setAccessibilityLabel(title)
        if showsSymbol {
            contentTintColor = isEnabled ? BrowserSurface.ink : BrowserSurface.muted
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: compact ? 12 : 12.5, weight: .medium),
            .foregroundColor: isEnabled ? foreground : BrowserSurface.muted,
            .paragraphStyle: paragraph,
        ])
        invalidateIntrinsicContentSize()
    }

    private var foreground: NSColor {
        switch variant {
        case .inverted: BrowserSurface.panel
        case .secondary: BrowserSurface.ink
        case .filter: selected ? BrowserSurface.ink : BrowserSurface.muted
        case .accent: BrowserSurface.tint.blended(withFraction: 0.35, of: BrowserSurface.ink) ?? BrowserSurface.ink
        case .destructive: BrowserSurface.error.blended(withFraction: 0.35, of: BrowserSurface.ink) ?? BrowserSurface.ink
        }
    }

    // The hit target is the entire square. Some SF Symbols have half-point
    // optical insets that would shrink the alignment rect inside a 32 pt frame.
    override var alignmentRectInsets: NSEdgeInsets {
        showsSymbol ? NSEdgeInsetsZero : super.alignmentRectInsets
    }

    override var intrinsicContentSize: NSSize {
        if showsSymbol { return NSSize(width: 32, height: 32) }
        let base = super.intrinsicContentSize
        return NSSize(width: max(base.width + (compact ? 18 : 24), compact ? 48 : 76),
                      height: max(base.height + 8, compact ? 27 : 32))
    }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { updateSurface() } }
    }

    override var isEnabled: Bool {
        didSet {
            if isEnabled != oldValue {
                setLabel(label)
                updateSurface()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInActiveApp], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateSurface(animated: true) }
    override func mouseExited(with event: NSEvent) { hovered = false; updateSurface(animated: true) }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focused = true; updateSurface() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focused = false; updateSurface() }
        return accepted
    }

    private func updateSurface(animated: Bool = false) {
        let color: NSColor
        var border = NSColor.clear
        if !isEnabled {
            color = .clear
        } else if showsSymbol {
            color = isHighlighted || selected ? BrowserSurface.selected : hovered ? BrowserSurface.hover : .clear
        } else {
            switch variant {
            case .inverted:
                color = BrowserSurface.ink.withAlphaComponent(isHighlighted ? 0.80 : hovered ? 0.92 : 1)
            case .secondary:
                color = isHighlighted ? BrowserSurface.ink.withAlphaComponent(0.11) : hovered ? BrowserSurface.hover : BrowserSurface.field
                border = BrowserSurface.ink.withAlphaComponent(hovered ? 0.24 : 0.14)
            case .filter:
                color = isHighlighted || selected ? BrowserSurface.selected : hovered ? BrowserSurface.hover : .clear
                border = selected ? BrowserSurface.rule : .clear
            case .accent, .destructive:
                let tint = variant == .destructive ? BrowserSurface.error : BrowserSurface.tint
                color = tint.withAlphaComponent(isHighlighted ? 0.22 : hovered ? 0.16 : 0.10)
                border = tint.withAlphaComponent(0.32)
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.setAnimationDuration(0.08)
        layer?.backgroundColor = color.cgColor
        layer?.borderWidth = focused ? 2 : 1
        layer?.borderColor = (focused ? BrowserSurface.tint : border).cgColor
        CATransaction.commit()
    }
}

/// A keyboard- and VoiceOver-operable matte row shared by history, handoffs and suggestions.
@MainActor
class BrowserListRow: NSButton {
    static let compactHeight: CGFloat = 40
    private(set) var rowHeight: CGFloat = 54
    private var attentionMark: NSImageView?
    private var textTrailing: NSLayoutConstraint?
    private var lineLabels: (glyph: NSImageView, title: NSTextField, detail: NSTextField)?
    var activate: () -> Void
    var selected = false {
        didSet {
            guard selected != oldValue else { return }
            setAccessibilitySelected(selected)
            updateSurface()
        }
    }
    private var hovered = false
    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { updateSurface() } } }

    init(activate: @escaping () -> Void) {
        self.activate = activate
        super.init(frame: .zero)
        setButtonType(.momentaryChange)
        isBordered = false
        focusRingType = .none
        BrowserSurface.layer(self, radius: 6)
        self.title = ""
        setAccessibilitySelected(false)
        // AppKit follows the visible part of the row as the clip moves.
        // Keep one area for its lifetime, including table-cell reuse.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInActiveApp],
                                       owner: self, userInfo: nil))
        target = self
        action = #selector(performAction)
    }

    convenience init(icon: String, title: String, subtitle: String? = nil, trailing: String? = nil,
                     accent: Bool = false, compact: Bool = false, description: String? = nil, activate: @escaping () -> Void) {
        self.init(activate: activate)
        rowHeight = description == nil ? (compact ? Self.compactHeight : 54) : 70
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
        if compact || subtitle?.isEmpty == false {
            let secondary = BrowserSurface.label(subtitle ?? "", size: 11, color: BrowserSurface.muted, mono: true)
            lines.addArrangedSubview(secondary)
            secondary.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor).isActive = true
            if compact || description == nil {
                secondary.isHidden = subtitle?.isEmpty != false
                lineLabels = (glyph, leading, secondary)
            }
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
            textTrailing = lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
            textTrailing?.isActive = true
        }
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 20),
            lines.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 11),
            lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: rowHeight),
        ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func updateLabels(icon: String, title: String, subtitle: String?, accent: Bool = false) {
        guard let labels = lineLabels else { return }
        showsFavicon = false
        labels.glyph.contentTintColor = accent ? BrowserSurface.tint : BrowserSurface.muted
        labels.glyph.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        if labels.title.stringValue != title { labels.title.stringValue = title }
        let detail = subtitle ?? ""
        if labels.detail.stringValue != detail { labels.detail.stringValue = detail }
        if labels.detail.isHidden != detail.isEmpty { labels.detail.isHidden = detail.isEmpty }
        toolTip = [title, subtitle].compactMap { $0 }.joined(separator: "\n")
        setAccessibilityLabel([title, subtitle].compactMap { $0 }.joined(separator: ", "))
    }

    func setGlyph(_ image: NSImage?, tint: NSColor?) {
        lineLabels?.glyph.contentTintColor = tint
        lineLabels?.glyph.image = image
    }

    // Keep the site icon visible during a request. The hand sits at the
    // trailing edge, independent of changes to the title and the favicon.
    func showAttention(_ visible: Bool) {
        guard visible != (attentionMark != nil) else { return }
        attentionMark?.removeFromSuperview()
        attentionMark = nil
        textTrailing?.constant = visible ? -34 : -10
        if visible {
            let mark = NSImageView(image: NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: nil) ?? NSImage())
            mark.contentTintColor = BrowserSurface.warning
            mark.setAccessibilityElement(false)
            mark.translatesAutoresizingMaskIntoConstraints = false
            addSubview(mark)
            NSLayoutConstraint.activate([
                mark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
                mark.centerYAnchor.constraint(equalTo: centerYAnchor),
                mark.widthAnchor.constraint(equalToConstant: 16),
            ])
            attentionMark = mark
        }
        updateSurface()
    }

    /// True once a cached favicon, not a monogram or symbol, fills the glyph.
    private(set) var showsFavicon = false

    func setSiteTile(_ content: SiteIconTile.Content) {
        guard let glyph = lineLabels?.glyph else { return }
        showsFavicon = content.isFavicon
        glyph.contentTintColor = nil
        glyph.image = SiteIconTile.image(content, side: 20)
    }

    @objc private func performAction() { activate() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    func resetHover() {
        if hovered { hovered = false; updateSurface() }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Scrolling a tracked row out of the clip view can skip mouseExited.
        guard hovered else { return }
        guard let window, visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else {
            resetHover()
            return
        }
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
        let base = selected || isHighlighted ? BrowserSurface.selected : hovered ? BrowserSurface.hover : BrowserSurface.chrome
        let color = attentionMark == nil ? (selected || isHighlighted || hovered ? base : .clear) :
            base.blended(withFraction: 0.12, of: BrowserSurface.warning) ?? base
        CATransaction.begin()
        CATransaction.setDisableActions(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.setAnimationDuration(0.08)
        layer?.backgroundColor = color.cgColor
        CATransaction.commit()
    }
}
