// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import Foundation
import VaporBrowserCore
import WebKit

/// Minimal custom dark-surface action button for the native handoff footer.
/// Uses pure GPU-composited `CALayer` state transitions (hover + press) with zero Aqua chrome.
@MainActor
final class HandoffActionButton: NSButton {
    private let normalColor: NSColor
    private let hoverColor: NSColor
    private let highlightedColor: NSColor
    private let normalBorderColor: NSColor?
    private let hoverBorderColor: NSColor?
    private let horizontalPadding: CGFloat
    private let minHeight: CGFloat
    private var isHovered = false {
        didSet {
            if isHovered != oldValue {
                updateLayerColors(animated: true)
            }
        }
    }
    private var hoverTrackingArea: NSTrackingArea?

    override var isHighlighted: Bool {
        didSet {
            if isHighlighted != oldValue {
                updateLayerColors(animated: false)
            }
        }
    }

    override var isEnabled: Bool {
        didSet { updateLayerColors(animated: false) }
    }

    func setLabel(_ label: String) {
        let attributes = attributedTitle.length > 0 ? attributedTitle.attributes(at: 0, effectiveRange: nil) : [:]
        attributedTitle = NSAttributedString(string: label, attributes: attributes)
        invalidateIntrinsicContentSize()
    }

    init(
        title: String,
        font: NSFont,
        textColor: NSColor,
        backgroundColor: NSColor,
        hoverBackgroundColor: NSColor,
        highlightedBackgroundColor: NSColor,
        borderColor: NSColor? = nil,
        hoverBorderColor: NSColor? = nil,
        horizontalPadding: CGFloat = 16,
        minHeight: CGFloat = 34
    ) {
        self.normalColor = backgroundColor
        self.hoverColor = hoverBackgroundColor
        self.highlightedColor = highlightedBackgroundColor
        self.normalBorderColor = borderColor
        self.hoverBorderColor = hoverBorderColor ?? borderColor
        self.horizontalPadding = horizontalPadding
        self.minHeight = minHeight
        super.init(frame: .zero)

        isBordered = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
        )

        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        if borderColor != nil || hoverBorderColor != nil {
            layer?.borderWidth = 1
        }
        updateLayerColors(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(
            width: max(base.width + horizontalPadding * 2, 76),
            height: max(base.height + 10, minHeight)
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
    }

    private func updateLayerColors(animated: Bool) {
        let targetBg = !isEnabled ? normalColor.withAlphaComponent(0.35)
            : (isHighlighted ? highlightedColor : (isHovered ? hoverColor : normalColor))
        let targetBorder = isHovered ? hoverBorderColor : normalBorderColor
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.08)
        layer?.backgroundColor = targetBg.cgColor
        if let targetBorder {
            layer?.borderColor = targetBorder.cgColor
        }
        CATransaction.commit()
    }
}


/// Vertically centered, inset text cell for the footer's link field.
final class HandoffLinkFieldCell: NSTextFieldCell {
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

/// Matte single-line field where a person pastes a link to open in this profile.
@MainActor
final class HandoffLinkField: NSTextField {
    override class var cellClass: AnyClass? {
        get { HandoffLinkFieldCell.self }
        set { _ = newValue }
    }

    private let idleBorder = NSColor(white: 1.0, alpha: 0.16)
    private let focusBorder = NSColor(srgbRed: 0xE8 / 255.0, green: 0x5D / 255.0, blue: 0x2A / 255.0, alpha: 0.85)
    private let errorBorder = NSColor(srgbRed: 0xE5 / 255.0, green: 0xA0 / 255.0, blue: 0x33 / 255.0, alpha: 0.9)

    var isInvalid = false { didSet { updateBorder() } }
    var onFocusChange: ((Bool) -> Void)?
    private var isEditingNow = false {
        didSet {
            updateBorder()
            if isEditingNow != oldValue { onFocusChange?(isEditingNow) }
        }
    }

    init(font: NSFont, textColor: NSColor, placeholderColor: NSColor) {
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
        self.font = font
        self.textColor = textColor
        placeholderAttributedString = NSAttributedString(
            string: "Paste a link (⌘V), such as one from an email",
            attributes: [.font: font, .foregroundColor: placeholderColor]
        )
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.06).cgColor
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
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

/// Matte Rex charcoal (`#1e1f22`) handoff footer pinned below a `WKWebView`.
///
/// The agent's instruction wraps to as many lines as it needs (up to `maxMessageLines`) and the
/// footer grows to fit, so nothing the agent asked the person to read is cut off. When the window
/// is too narrow for the text and the actions side by side, the actions move below the text.
@MainActor
public final class HandoffFooterView: NSView, NSTextFieldDelegate {
    /// The shortest the footer gets: one line of instruction beside the actions.
    public static let minimumHeight: CGFloat = 56

    static let maxMessageLines = 6
    static let maxNoticeLines = 4

    private enum Metrics {
        static let horizontalPadding: CGFloat = 16
        static let verticalPadding: CGFloat = 12
        static let dotSize: CGFloat = 8
        static let dotGap: CGFloat = 10
        static let lineGap: CGFloat = 3
        static let columnGap: CGFloat = 16
        static let buttonSpacing: CGFloat = 8
        static let buttonHeight: CGFloat = 32
        static let linkRowHeight: CGFloat = 30
        static let linkRowGap: CGFloat = 8
        static let stackGap: CGFloat = 10
        static let minimumTextWidthBesideActions: CGFloat = 300
    }

    private static let primaryColor = NSColor(srgbRed: 0xF0 / 255.0, green: 0xF0 / 255.0, blue: 0xF2 / 255.0, alpha: 1.0)
    private static let mutedColor = NSColor(srgbRed: 0x8E / 255.0, green: 0x91 / 255.0, blue: 0x98 / 255.0, alpha: 1.0)
    private static let terracotta = NSColor(srgbRed: 0xE8 / 255.0, green: 0x5D / 255.0, blue: 0x2A / 255.0, alpha: 1.0)
    private static let amber = NSColor(srgbRed: 0xE5 / 255.0, green: 0xA0 / 255.0, blue: 0x33 / 255.0, alpha: 1.0)
    private static let amberText = NSColor(srgbRed: 0xF0 / 255.0, green: 0xC6 / 255.0, blue: 0x74 / 255.0, alpha: 1.0)

    static let webAuthnNotice = "Vapor Browser could not use the security key or passkey this page asked for. "
        + "Pick another way to sign in, such as a code or an emailed link. "
        + "To use an emailed link, choose Open link and paste it."
    static let missingPasskeyNotice = "This page asked for a passkey that isn't saved in this profile. "
        + "Pick another way to sign in, such as a code or an emailed link."
    static let needsPersonNotice = "This page asked for a passkey while the window was hidden. "
        + "Saving one, or using one another page saved, needs your approval: start it again from the page."
    static let framePasskeyNotice = "A frame inside this page asked for a passkey. "
        + "Vapor Browser serves passkeys to the main page only. "
        + "Pick another way to sign in, such as a code or an emailed link."

    static func noticeText(_ notice: PasskeyNotice) -> String {
        switch notice {
        case .otherDevice: return webAuthnNotice
        case .noSavedPasskey: return missingPasskeyNotice
        case .needsPerson: return needsPersonNotice
        case .frame: return framePasskeyNotice
        case .phoneBluetooth:
            return "Turn on Bluetooth on both devices and allow Vapor Browser under Privacy & Security → Bluetooth. Then try again from the site."
        case .phoneUnavailable:
            return "The phone passkey request did not finish. Try again with your phone nearby, or pick another way to sign in."
        }
    }
    static let invalidLinkMessage = "That isn't a web link. Paste a link that starts with https:// or http://."

    private let profile: String
    private var location: URL?
    let messageLabel: NSTextField
    let noticeLabel: NSTextField
    let subtitleLabel: NSTextField
    let linkField: HandoffLinkField
    let linkOpenButton: HandoffActionButton
    let linkCloseButton: HandoffActionButton
    let openExternalButton: HandoffActionButton
    let openLinkButton: HandoffActionButton
    let cancelButton: HandoffActionButton
    let doneButton: HandoffActionButton
    private let statusDot = NSView()
    private let hairline = NSView()

    public private(set) var isHandoffActive = true
    public private(set) var isWebAuthnBlocked = false
    /// The passkey case the notice explains, while it shows.
    public private(set) var webAuthnNotice: PasskeyNotice?
    public private(set) var isLinkEntryVisible = false
    private var isShowingLinkError = false

    public var onDone: (() -> Void)?
    public var onCancel: (() -> Void)?
    public var onHide: (() -> Void)?
    public var onOpenExternal: (() -> Void)?
    /// Called with the link a person pasted; the owner loads it in this tab's profile.
    public var onOpenLink: ((URL) -> Void)?

    public init(profile: String, initialMessage: String, initialURL: URL? = nil) {
        self.profile = profile
        self.location = initialURL

        let primaryFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        let noticeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let secondaryFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let buttonFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium)

        func wrappingLabel(_ text: String, font: NSFont, color: NSColor, lines: Int) -> NSTextField {
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = font
            label.textColor = color
            label.maximumNumberOfLines = lines
            label.lineBreakMode = .byWordWrapping
            label.cell?.truncatesLastVisibleLine = true
            label.isSelectable = true
            return label
        }

        func secondaryButton(_ title: String) -> HandoffActionButton {
            HandoffActionButton(
                title: title,
                font: buttonFont,
                textColor: NSColor(srgbRed: 0xD2 / 255.0, green: 0xD4 / 255.0, blue: 0xDA / 255.0, alpha: 1.0),
                backgroundColor: NSColor(white: 1.0, alpha: 0.08),
                hoverBackgroundColor: NSColor(white: 1.0, alpha: 0.12),
                highlightedBackgroundColor: NSColor(white: 1.0, alpha: 0.16),
                borderColor: NSColor(white: 1.0, alpha: 0.14),
                hoverBorderColor: NSColor(white: 1.0, alpha: 0.22),
                horizontalPadding: 12,
                minHeight: Metrics.buttonHeight
            )
        }

        messageLabel = wrappingLabel(initialMessage, font: primaryFont, color: Self.primaryColor, lines: Self.maxMessageLines)
        noticeLabel = wrappingLabel(Self.webAuthnNotice, font: noticeFont, color: Self.amberText, lines: Self.maxNoticeLines)
        noticeLabel.isHidden = true

        subtitleLabel = NSTextField(labelWithString: Self.formatSubtitle(profile: profile, url: initialURL))
        subtitleLabel.font = secondaryFont
        subtitleLabel.textColor = Self.mutedColor
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        linkField = HandoffLinkField(font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
                                     textColor: Self.primaryColor, placeholderColor: Self.mutedColor)
        linkField.isHidden = true

        linkOpenButton = HandoffActionButton(
            title: "Open",
            font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold),
            textColor: .white,
            backgroundColor: Self.terracotta,
            hoverBackgroundColor: NSColor(srgbRed: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0x39 / 255.0, alpha: 1.0),
            highlightedBackgroundColor: NSColor(srgbRed: 0xCC / 255.0, green: 0x4E / 255.0, blue: 0x20 / 255.0, alpha: 1.0),
            horizontalPadding: 12,
            minHeight: Metrics.linkRowHeight
        )
        linkOpenButton.toolTip = "Open the link in this window (Return)"
        linkOpenButton.isHidden = true
        linkCloseButton = secondaryButton("Close")
        linkCloseButton.toolTip = "Close the link field (Esc)"
        linkCloseButton.isHidden = true

        openExternalButton = HandoffActionButton(
            title: "Open in browser",
            font: buttonFont,
            textColor: Self.amberText,
            backgroundColor: Self.amber.withAlphaComponent(0.14),
            hoverBackgroundColor: Self.amber.withAlphaComponent(0.22),
            highlightedBackgroundColor: Self.amber.withAlphaComponent(0.30),
            borderColor: Self.amber.withAlphaComponent(0.35),
            hoverBorderColor: Self.amber.withAlphaComponent(0.55),
            horizontalPadding: 12,
            minHeight: Metrics.buttonHeight
        )
        openExternalButton.toolTip = "Open this page in your default browser. A sign-in there is not saved to this profile."
        openExternalButton.isHidden = true

        openLinkButton = secondaryButton("Open link")
        openLinkButton.keyEquivalent = "l"
        openLinkButton.keyEquivalentModifierMask = [.command]
        openLinkButton.toolTip = "Open a link in this window, such as a sign-in link from an email (⌘L)"

        cancelButton = secondaryButton("Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.keyEquivalentModifierMask = []
        cancelButton.toolTip = "Cancel handoff and hide this window (Esc)"

        doneButton = HandoffActionButton(
            title: "Return to agent",
            font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold),
            textColor: .white,
            backgroundColor: Self.terracotta,
            hoverBackgroundColor: NSColor(srgbRed: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0x39 / 255.0, alpha: 1.0),
            highlightedBackgroundColor: NSColor(srgbRed: 0xCC / 255.0, green: 0x4E / 255.0, blue: 0x20 / 255.0, alpha: 1.0),
            horizontalPadding: 16,
            minHeight: Metrics.buttonHeight
        )
        doneButton.keyEquivalent = "\r"
        doneButton.keyEquivalentModifierMask = [.command]
        doneButton.toolTip = "Return control to the agent and keep this page open (⌘↩)"

        super.init(frame: NSRect(x: 0, y: 0, width: 1280, height: Self.minimumHeight))

        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.backgroundColor = NSColor(srgbRed: 0x1E / 255.0, green: 0x1F / 255.0, blue: 0x22 / 255.0, alpha: 1.0).cgColor
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        statusDot.wantsLayer = true
        statusDot.layer?.backgroundColor = Self.terracotta.cgColor
        statusDot.layer?.cornerRadius = Metrics.dotSize / 2

        for (button, action) in [
            (openExternalButton, #selector(handleOpenExternalClick)),
            (openLinkButton, #selector(handleOpenLinkClick)),
            (cancelButton, #selector(handleCancelClick)),
            (doneButton, #selector(handleDoneClick)),
            (linkOpenButton, #selector(handleLinkOpenClick)),
            (linkCloseButton, #selector(handleLinkCloseClick)),
        ] {
            button.target = self
            button.action = action
        }
        linkField.delegate = self
        linkField.onFocusChange = { [weak self] focused in
            guard let self else { return }
            self.setEscapeClosesLinkField(focused && self.isLinkEntryVisible)
        }

        // Subviews are placed by `layout()`; only the footer itself takes part in Auto Layout.
        for view in [hairline, statusDot, messageLabel, noticeLabel, subtitleLabel, linkField, linkOpenButton,
                     linkCloseButton, openExternalButton, openLinkButton, cancelButton, doneButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isFlipped: Bool { true }

    // MARK: Layout

    private struct Plan {
        var height: CGFloat
        var actionsBesideText: Bool
        var subtitleInActionRow: Bool
        var textWidth: CGFloat
        var messageHeight: CGFloat
        var noticeHeight: CGFloat
        var subtitleHeight: CGFloat
        var textBlockHeight: CGFloat
        /// Whether the instruction or notice needs more lines than its cap at this width.
        var truncates: Bool
    }

    private var visibleActions: [HandoffActionButton] {
        [openExternalButton, openLinkButton, cancelButton, doneButton].filter { !$0.isHidden }
    }

    /// The height `label` needs at `width`, capped at `maxLines`, and whether the cap cut it.
    private static func height(of label: NSTextField, width: CGFloat, maxLines: Int) -> (CGFloat, Bool) {
        guard !label.isHidden, width > 0, let cell = label.cell, let font = label.font else { return (0, false) }
        // The label's own line cap would also cap this measurement, so lift it while measuring.
        let cap = label.maximumNumberOfLines
        label.maximumNumberOfLines = 0
        let measured = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 100_000)).height
        label.maximumNumberOfLines = cap
        guard measured.isFinite else { return (0, false) }
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        let limit = ceil(lineHeight * CGFloat(maxLines)) + 4
        return (ceil(min(measured, limit)), measured > limit + 0.5)
    }

    private var actionsWidth: CGFloat {
        let actions = visibleActions
        return actions.reduce(0) { $0 + $1.intrinsicContentSize.width }
            + CGFloat(max(0, actions.count - 1)) * Metrics.buttonSpacing
    }

    /// Lays the text out beside the actions or above them. The footer takes whichever
    /// arrangement is shorter, so a long instruction or notice gets the full width it needs.
    private func plan(forWidth width: CGFloat) -> Plan {
        let textX = Metrics.horizontalPadding + Metrics.dotSize + Metrics.dotGap
        let below = candidate(width: width, besideActions: false,
                              textWidth: max(80, width - textX - Metrics.horizontalPadding))
        let besideWidth = width - textX - Metrics.horizontalPadding - actionsWidth - Metrics.columnGap
        guard besideWidth >= Metrics.minimumTextWidthBesideActions else { return below }
        let beside = candidate(width: width, besideActions: true, textWidth: besideWidth)
        // Never take the shorter arrangement because it cuts text the other one shows whole.
        if beside.truncates != below.truncates { return beside.truncates ? below : beside }
        return beside.height <= below.height ? beside : below
    }

    private func candidate(width: CGFloat, besideActions: Bool, textWidth: CGFloat) -> Plan {
        let actions = actionsWidth
        let (message, messageCut) = Self.height(of: messageLabel, width: textWidth, maxLines: Self.maxMessageLines)
        let (notice, noticeCut) = Self.height(of: noticeLabel, width: textWidth, maxLines: Self.maxNoticeLines)
        let subtitleSize = subtitleLabel.intrinsicContentSize
        let subtitle = ceil(subtitleSize.height)
        // Below the text, the profile line shares the actions' row when it fits there whole.
        let rowRoom = width - Metrics.horizontalPadding * 2 - actions - Metrics.columnGap
        let subtitleInRow = !besideActions && subtitleSize.width <= rowRoom
        var block = message
        if notice > 0 { block += Metrics.lineGap + notice }
        if !subtitleInRow { block += Metrics.lineGap + subtitle }
        let linkRow = isLinkEntryVisible ? Metrics.linkRowGap + Metrics.linkRowHeight : 0
        let height = besideActions
            ? Metrics.verticalPadding * 2 + max(block, Metrics.buttonHeight) + linkRow
            : Metrics.verticalPadding * 2 + block + linkRow + Metrics.stackGap + Metrics.buttonHeight
        return Plan(height: ceil(max(Self.minimumHeight, height)), actionsBesideText: besideActions,
                    subtitleInActionRow: subtitleInRow, textWidth: textWidth, messageHeight: message,
                    noticeHeight: notice, subtitleHeight: subtitle, textBlockHeight: block,
                    truncates: messageCut || noticeCut)
    }

    /// The height this footer needs at `width` so every line of the instruction, notice, and
    /// actions is visible.
    public func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        plan(forWidth: width).height
    }

    /// Whether the actions sit beside the text (wide windows) or below it (narrow windows).
    public func actionsBesideText(forWidth width: CGFloat) -> Bool {
        plan(forWidth: width).actionsBesideText
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: fittingHeight(forWidth: bounds.width > 0 ? bounds.width : 900))
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged {
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    private func contentChanged() {
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func place(_ view: NSView, _ rect: NSRect) {
        view.frame = backingAlignedRect(rect, options: .alignAllEdgesNearest)
    }

    public override func layout() {
        super.layout()
        let width = bounds.width
        let plan = plan(forWidth: width)
        let pad = Metrics.horizontalPadding
        let textX = pad + Metrics.dotSize + Metrics.dotGap

        place(hairline, NSRect(x: 0, y: 0, width: width, height: 1))

        let topRegion = plan.actionsBesideText ? max(plan.textBlockHeight, Metrics.buttonHeight) : plan.textBlockHeight
        var y = Metrics.verticalPadding + (plan.actionsBesideText ? (topRegion - plan.textBlockHeight) / 2 : 0)
        let firstLine = messageLabel.font.map { NSLayoutManager().defaultLineHeight(for: $0) } ?? 16
        place(statusDot, NSRect(x: pad, y: y + (firstLine - Metrics.dotSize) / 2,
                                 width: Metrics.dotSize, height: Metrics.dotSize))
        place(messageLabel, NSRect(x: textX, y: y, width: plan.textWidth, height: plan.messageHeight))
        y += plan.messageHeight + Metrics.lineGap
        if plan.noticeHeight > 0 {
            place(noticeLabel, NSRect(x: textX, y: y, width: plan.textWidth, height: plan.noticeHeight))
            y += plan.noticeHeight + Metrics.lineGap
        }
        if !plan.subtitleInActionRow {
            place(subtitleLabel, NSRect(x: textX, y: y, width: plan.textWidth, height: plan.subtitleHeight))
        }

        var below = Metrics.verticalPadding + topRegion
        if isLinkEntryVisible {
            below += Metrics.linkRowGap
            let openWidth = linkOpenButton.intrinsicContentSize.width
            let closeWidth = linkCloseButton.intrinsicContentSize.width
            let fieldWidth = max(120, plan.textWidth - openWidth - closeWidth - Metrics.buttonSpacing * 2)
            place(linkField, NSRect(x: textX, y: below, width: fieldWidth, height: Metrics.linkRowHeight))
            place(linkOpenButton, NSRect(x: linkField.frame.maxX + Metrics.buttonSpacing, y: below,
                                          width: openWidth, height: Metrics.linkRowHeight))
            place(linkCloseButton, NSRect(x: linkOpenButton.frame.maxX + Metrics.buttonSpacing, y: below,
                                           width: closeWidth, height: Metrics.linkRowHeight))
            below += Metrics.linkRowHeight
        }

        let actionsY = plan.actionsBesideText
            ? Metrics.verticalPadding + (topRegion - Metrics.buttonHeight) / 2
            : below + Metrics.stackGap
        var x = width - pad
        for button in visibleActions.reversed() {
            let buttonWidth = button.intrinsicContentSize.width
            x -= buttonWidth
            place(button, NSRect(x: x, y: actionsY, width: buttonWidth, height: Metrics.buttonHeight))
            x -= Metrics.buttonSpacing
        }
        if plan.subtitleInActionRow {
            let subtitleWidth = max(0, x + Metrics.buttonSpacing - Metrics.columnGap - pad)
            place(subtitleLabel, NSRect(x: pad, y: actionsY + (Metrics.buttonHeight - plan.subtitleHeight) / 2,
                                         width: subtitleWidth, height: plan.subtitleHeight))
        }
    }

    // MARK: State

    public func updateMessage(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != messageLabel.stringValue else { return }
        messageLabel.stringValue = trimmed
        messageLabel.toolTip = trimmed
        contentChanged()
    }

    public func updateLocation(url: URL?) {
        location = url
        if !isShowingLinkError {
            subtitleLabel.stringValue = Self.formatSubtitle(profile: profile, url: url)
            contentChanged()
        }
    }

    public func beginHandoff(message: String) {
        isHandoffActive = true
        setWebAuthnNotice(visible: false)
        updateMessage(message)
        doneButton.setLabel("Return to agent")
        doneButton.isEnabled = true
        cancelButton.setLabel("Cancel")
        cancelButton.toolTip = "Cancel handoff and hide this window (Esc)"
        openLinkButton.isHidden = false
        statusDot.layer?.backgroundColor = Self.terracotta.cgColor
        contentChanged()
    }

    public func finishHandoff(status: String) {
        isHandoffActive = false
        setWebAuthnNotice(visible: false)
        hideLinkEntry()
        let returned = status == "done"
        updateMessage(returned ? "Control returned. Page stays open." : "Handoff cancelled. Agent has control.")
        doneButton.setLabel(returned ? "Returned" : "Cancelled")
        doneButton.isEnabled = false
        cancelButton.setLabel("Hide")
        cancelButton.toolTip = "Hide this window (Esc)"
        openLinkButton.isHidden = true
        statusDot.layer?.backgroundColor = Self.mutedColor.cgColor
        contentChanged()
    }

    /// Shows why a passkey or security-key request failed, below the agent's instruction so the
    /// instruction stays visible, and points to sign-in methods that work here.
    public func showWebAuthnBlockedNotice(_ notice: PasskeyNotice = .otherDevice) {
        noticeLabel.stringValue = Self.noticeText(notice)
        webAuthnNotice = notice
        setWebAuthnNotice(visible: true)
        // Another browser may hold the passkey or reach the security key; saving needs no other browser.
        openExternalButton.isHidden = notice == .needsPerson
        statusDot.layer?.backgroundColor = Self.amber.cgColor
        contentChanged()
    }

    private func setWebAuthnNotice(visible: Bool) {
        isWebAuthnBlocked = visible
        if !visible { webAuthnNotice = nil }
        noticeLabel.isHidden = !visible
        openExternalButton.isHidden = !visible
    }

    // MARK: Open link

    /// Shows the link field and focuses it, ready for ⌘V. It reads the clipboard only when the
    /// person pastes, so macOS never asks for clipboard access. `prefill` fills in a web link.
    public func showLinkEntry(prefill: String? = nil) {
        if !isLinkEntryVisible {
            isLinkEntryVisible = true
            linkField.stringValue = prefill.flatMap {
                HandoffLink.parse($0) != nil ? $0.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            } ?? ""
            for view in [linkField, linkOpenButton, linkCloseButton] as [NSView] { view.isHidden = false }
            contentChanged()
            layoutSubtreeIfNeeded()
        }
        window?.makeFirstResponder(linkField)
        linkField.currentEditor()?.selectAll(nil)
    }

    public func hideLinkEntry() {
        guard isLinkEntryVisible else { return }
        if window?.firstResponder === linkField.currentEditor() { window?.makeFirstResponder(nil) }
        isLinkEntryVisible = false
        for view in [linkField, linkOpenButton, linkCloseButton] as [NSView] { view.isHidden = true }
        linkField.stringValue = ""
        clearLinkError()
        setEscapeClosesLinkField(false)
        contentChanged()
    }

    /// Opens the typed link in this window. Returns `false` and explains when it is not a web link.
    @discardableResult
    public func submitLink() -> Bool {
        guard let url = HandoffLink.parse(linkField.stringValue) else {
            isShowingLinkError = true
            linkField.isInvalid = true
            subtitleLabel.stringValue = Self.invalidLinkMessage
            subtitleLabel.textColor = Self.amberText
            contentChanged()
            return false
        }
        hideLinkEntry()
        onOpenLink?(url)
        return true
    }

    private func clearLinkError() {
        guard isShowingLinkError else { return }
        isShowingLinkError = false
        linkField.isInvalid = false
        subtitleLabel.textColor = Self.mutedColor
        subtitleLabel.stringValue = Self.formatSubtitle(profile: profile, url: location)
        contentChanged()
    }

    /// While the link field has focus, Esc closes the field; elsewhere Esc cancels the handoff.
    func setEscapeClosesLinkField(_ closesField: Bool) {
        cancelButton.keyEquivalent = closesField ? "" : "\u{1b}"
        cancelButton.keyEquivalentModifierMask = []
    }

    public func controlTextDidChange(_ obj: Notification) {
        clearLinkError()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            submitLink()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hideLinkEntry()
            return true
        default:
            return false
        }
    }

    // MARK: Actions

    @objc private func handleOpenExternalClick() {
        onOpenExternal?()
    }

    @objc private func handleOpenLinkClick() {
        guard isHandoffActive else { return }
        if isLinkEntryVisible { hideLinkEntry() } else { showLinkEntry() }
    }

    @objc private func handleLinkOpenClick() {
        submitLink()
    }

    @objc private func handleLinkCloseClick() {
        hideLinkEntry()
    }

    @objc private func handleDoneClick() {
        guard isHandoffActive else { return }
        onDone?()
    }

    @objc private func handleCancelClick() {
        if isHandoffActive { onCancel?() } else { onHide?() }
    }

    static func formatSubtitle(profile: String, url: URL?) -> String {
        if let host = url?.host, !host.isEmpty {
            return "profile: \(profile) · \(host)"
        }
        if let scheme = url?.scheme, !scheme.isEmpty, let abs = url?.absoluteString, abs != "about:blank" {
            return "profile: \(profile) · \(abs)"
        }
        return "profile: \(profile)"
    }
}

/// Assembles a vertical container view with `WKWebView` above `HandoffFooterView` inside an `NSWindow`.
@MainActor
public func installHandoffContentView(
    in window: NSWindow,
    webView: WKWebView,
    profile: String,
    initialMessage: String,
    initialURL: URL? = nil
) -> HandoffFooterView {
    window.contentMinSize = NSSize(width: 560, height: 388)
    let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
    container.wantsLayer = true
    container.layerContentsRedrawPolicy = .onSetNeedsDisplay
    container.autoresizingMask = [.width, .height]

    webView.translatesAutoresizingMaskIntoConstraints = false
    let footer = HandoffFooterView(
        profile: profile,
        initialMessage: initialMessage,
        initialURL: initialURL
    )

    container.addSubview(webView)
    container.addSubview(footer)

    // The footer's height comes from its intrinsic size, which follows the text it shows.
    // WKWebView has no intrinsic height, so it takes the rest of the window.
    NSLayoutConstraint.activate([
        webView.topAnchor.constraint(equalTo: container.topAnchor),
        webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        webView.bottomAnchor.constraint(equalTo: footer.topAnchor),

        footer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        footer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        footer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])

    window.contentView = container
    return footer
}
