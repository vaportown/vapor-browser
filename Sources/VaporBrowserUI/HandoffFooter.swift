// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import Foundation
import VaporBrowserCore
import WebKit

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
    private static let pickLines = 6

    private enum Metrics {
        static let horizontalPadding: CGFloat = 16
        static let verticalPadding: CGFloat = 12
        static let dotSize: CGFloat = 16
        static let dotGap: CGFloat = 10
        static let lineGap: CGFloat = 3
        static let columnGap: CGFloat = 16
        static let buttonSpacing: CGFloat = 8
        static let buttonHeight: CGFloat = 32
        static let linkRowHeight = buttonHeight
        static let linkRowGap: CGFloat = 8
        static let stackGap: CGFloat = 10
        static let minimumTextWidthBesideActions: CGFloat = 300
    }

    private static let amberText = BrowserSurface.warning.blended(withFraction: 0.35, of: BrowserSurface.ink) ?? BrowserSurface.ink

    static let webAuthnNotice = "Vapor Browser could not use the security key or passkey. "
        + "Choose a sign-in option on the page."
    static let missingPasskeyNotice = "This page asked for a passkey that isn't saved in this profile. "
        + "Choose a sign-in option on the page."
    static let needsPersonNotice = "This page asked for a passkey while the window was hidden. "
        + "Try again on the page to review the request."
    static let framePasskeyNotice = "This embedded sign-in can’t use a passkey here. Choose another option on the page."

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
    static let invalidLinkMessage = "Paste a link starting with https:// or http://."

    private let profile: String
    private var location: URL?
    let messageLabel: NSTextField
    let noticeLabel: NSTextField
    let subtitleLabel: NSTextField
    let linkField: BrowserInputField
    let linkOpenButton: BrowserActionButton
    let linkCloseButton: BrowserActionButton
    let backButton: BrowserActionButton
    let openExternalButton: BrowserActionButton
    let openLinkButton: BrowserActionButton
    let reactButton = BrowserActionButton(title: "Add React")
    var onReact: (() -> Void)?
    let phoneButton = BrowserActionButton(title: "iPhone")
    let watchButton = BrowserActionButton(title: "Watch")
    let passkeyButton = BrowserActionButton(title: "Use passkey", variant: .accent)
    private var passkeyOffer: (id: UUID, choice: CheckedContinuation<Bool, Never>)?
    var onPasskeyOffersEnded: (() -> Void)?
    let cancelButton: BrowserActionButton
    let doneButton: BrowserActionButton
    private var returned = false
    private let statusDot = NSImageView()
    // The workspace shows the address above the page. A standalone handoff
    // keeps the site here, including during a transfer to a paired device.
    var showsAddressAbovePage = false {
        didSet {
            guard oldValue != showsAddressAbovePage else { return }
            updateLocation(url: location)
        }
    }

    private var identity: String {
        showsAddressAbovePage ? profile : Self.formatSubtitle(profile: profile, url: location)
    }
    private let hairline = NSView()

    public private(set) var isHandoffActive = true
    public var isWebAuthnBlocked: Bool { webAuthnNotice != nil }
    /// The passkey case the notice explains, while it shows.
    public private(set) var webAuthnNotice: PasskeyNotice?
    private var embeddedSignIn = false
    public private(set) var isLinkEntryVisible = false
    var onNavigationChange: ((Bool) -> Void)?
    var navigationSuspended = false {
        didSet {
            guard navigationSuspended != oldValue else { return }
            updateActions()
            contentChanged()
        }
    }

    var supportsPasskeyOffers: Bool { isHandoffActive || isBrowsing }

    var allowsNavigation: Bool {
        supportsPasskeyOffers && !isPicking && !isLinkEntryVisible && phoneStatus == nil && !navigationSuspended
    }

    var canGoBack = false {
        didSet {
            if canGoBack != oldValue {
                updateActions()
                contentChanged()
            }
        }
    }
    private var isShowingLinkError = false
    private var isBrowsing = false
    private var isPicking = false
    private var hasSelection = false

    public var onDone: (() -> Void)?
    public var onCancel: (() -> Void)?
    public var onHide: (() -> Void)?
    var onBack: (() -> Void)? { didSet { updateActions(); contentChanged() } }
    public var onOpenExternal: (() -> Void)?
    /// Called with the link a person pasted; the owner loads it in this tab's profile.
    public var onOpenLink: ((URL) -> Void)?
    package var onPhone: (() -> Void)? { didSet { updateActions(); contentChanged() } }
    package var onMacWatch: (() -> Void)? { didSet { updateActions(); contentChanged() } }
    private var phoneStatus: String?

    public init(profile: String, initialMessage: String, initialURL: URL? = nil) {
        self.profile = profile
        self.location = initialURL

        let primaryFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        let noticeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let secondaryFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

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

        messageLabel = wrappingLabel(initialMessage, font: primaryFont, color: BrowserSurface.ink, lines: Self.maxMessageLines)
        messageLabel.toolTip = initialMessage
        noticeLabel = wrappingLabel(Self.webAuthnNotice, font: noticeFont, color: Self.amberText, lines: Self.maxNoticeLines)
        noticeLabel.isHidden = true

        subtitleLabel = NSTextField(labelWithString: Self.formatSubtitle(profile: profile, url: initialURL))
        subtitleLabel.toolTip = subtitleLabel.stringValue
        subtitleLabel.font = secondaryFont
        subtitleLabel.textColor = BrowserSurface.muted
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        linkField = BrowserInputField(label: "Link to open in this profile", placeholder: "Paste a link (⌘V)", size: 12.5)
        linkField.isHidden = true

        linkOpenButton = BrowserActionButton(title: "Open link", variant: .inverted)
        linkOpenButton.toolTip = "Open the link in this window (Return)"
        linkCloseButton = BrowserActionButton(title: "Close")
        linkCloseButton.keyEquivalentModifierMask = []
        linkCloseButton.toolTip = "Close the link field (Esc)"

        backButton = BrowserActionButton(title: "Back", symbol: "chevron.left")
        // Layout skips hidden controls. Match the symbol's width constraint before
        // AppKit converts the initial frame to autoresizing constraints.
        backButton.setFrameSize(backButton.intrinsicContentSize)
        backButton.toolTip = "Go back to the previous page (⌘[)"

        openExternalButton = BrowserActionButton(title: "Open externally")
        openExternalButton.toolTip = "Open this page in your default browser. Signing in there does not sign you in here."
        openLinkButton = BrowserActionButton(title: "Open link")
        openLinkButton.keyEquivalent = "l"
        openLinkButton.keyEquivalentModifierMask = [.command]
        openLinkButton.toolTip = "Open a link in this window, such as a sign-in link from an email (⌘L)"
        phoneButton.toolTip = "Pair your iPhone or share this tab"
        #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
        watchButton.toolTip = "Choose this Mac or your paired iPhone to watch in Vapor"
        #else
        watchButton.toolTip = "Watch this tab in Vapor on this Mac"
        #endif
        passkeyButton.toolTip = "Review the site’s sign-in request and choose a passkey."

        cancelButton = BrowserActionButton(title: "Cancel")
        cancelButton.keyEquivalentModifierMask = []
        cancelButton.toolTip = "Cancel handoff and hide this window (Esc)"

        doneButton = BrowserActionButton(title: "Return to agent", variant: .inverted)
        doneButton.keyEquivalent = "\r"
        doneButton.keyEquivalentModifierMask = [.command]
        doneButton.toolTip = "Return control to the agent and keep this page open (⌘↩)"

        super.init(frame: NSRect(x: 0, y: 0, width: 1280, height: Self.minimumHeight))

        BrowserSurface.layer(self, color: BrowserSurface.chrome)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        BrowserSurface.layer(hairline, color: BrowserSurface.rule)
        BrowserSurface.layer(statusDot)
        statusDot.setAccessibilityElement(false)

        for (button, action) in [
            (backButton, #selector(handleBackClick)),
            (openExternalButton, #selector(handleOpenExternalClick)),
            (openLinkButton, #selector(handleOpenLinkClick)),
            (phoneButton, #selector(handlePhoneClick)),
            (watchButton, #selector(handleWatchClick)),
            (passkeyButton, #selector(handlePasskeyClick)),
            (reactButton, #selector(handleReactClick)),
            (cancelButton, #selector(handleCancelClick)),
            (doneButton, #selector(handleDoneClick)),
            (linkOpenButton, #selector(handleLinkOpenClick)),
            (linkCloseButton, #selector(handleLinkCloseClick)),
        ] {
            button.target = self
            button.action = action
        }
        linkField.delegate = self
        updateActions()

        // Subviews are placed by `layout()`; only the footer itself takes part in Auto Layout.
        for view in [hairline, statusDot, messageLabel, noticeLabel, subtitleLabel, linkField, linkCloseButton,
                     linkOpenButton, backButton, openExternalButton, phoneButton, watchButton, passkeyButton, openLinkButton,
                     reactButton, cancelButton, doneButton] as [NSView] {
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

    private var visibleActions: [BrowserActionButton] {
        [backButton, openExternalButton, phoneButton, watchButton, openLinkButton, reactButton, cancelButton, doneButton]
            .filter { !$0.isHidden }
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

    private func actionWidth(_ button: BrowserActionButton) -> CGFloat {
        // Switching between Add and Remove must leave the web view in place.
        button === reactButton ? 132 : button.intrinsicContentSize.width
    }

    private var actionsWidth: CGFloat {
        let actions = visibleActions
        return actions.reduce(0) { $0 + actionWidth($1) }
            + CGFloat(max(0, actions.count - 1)) * Metrics.buttonSpacing
    }

    // AppKit asks for the intrinsic height and then lays out the same labels.
    // Keep just the current plan, with no message or page data in it.
    private var measured: (width: CGFloat, plan: Plan)?

    private func plan(forWidth width: CGFloat) -> Plan {
        if let measured, measured.width == width { return measured.plan }
        let plan = measure(width: width, actions: actionsWidth)
        measured = (width, plan)
        return plan
    }

    /// Lays the text out beside the actions or above them. The footer takes whichever
    /// arrangement is shorter, so a long instruction or notice gets the full width it needs.
    private func measure(width: CGFloat, actions: CGFloat) -> Plan {
        let textX = Metrics.horizontalPadding + Metrics.dotSize + Metrics.dotGap
        if isLinkEntryVisible {
            return candidate(width: width, actions: actions, besideActions: true, textWidth: max(80, width - textX - Metrics.horizontalPadding))
        }
        // Keep the passkey choice beside the instruction so it never displaces Cancel
        // or Return to agent on a narrow handoff.
        let offer = passkeyButton.isHidden ? 0 : passkeyButton.intrinsicContentSize.width + Metrics.columnGap
        let textRoom = width - textX - Metrics.horizontalPadding - offer
        let below = candidate(width: width, actions: actions, besideActions: false, textWidth: max(80, textRoom))
        let besideWidth = textRoom - actions - Metrics.columnGap
        // A picker or shared tab needs the text width of the smallest handoff.
        // Keep it independent of the status so a change from waiting to sharing
        // can’t resize the page under the pointer.
        let minimum = isPicking || phoneStatus != nil ? 510 : Metrics.minimumTextWidthBesideActions
        guard besideWidth >= minimum else { return below }
        let beside = candidate(width: width, actions: actions, besideActions: true, textWidth: besideWidth)
        // Never take the shorter arrangement because it cuts text the other one shows whole.
        if beside.truncates != below.truncates { return beside.truncates ? below : beside }
        return beside.height <= below.height ? beside : below
    }

    private func candidate(width: CGFloat, actions: CGFloat, besideActions: Bool, textWidth: CGFloat) -> Plan {
        let (message, messageCut) = Self.height(of: messageLabel, width: textWidth, maxLines: Self.maxMessageLines)
        let (notice, noticeCut) = Self.height(of: noticeLabel, width: textWidth, maxLines: noticeLabel.maximumNumberOfLines)
        let subtitleSize = subtitleLabel.intrinsicContentSize
        let subtitle = ceil(subtitleSize.height)
        // Below the text, the profile line shares the actions' row when it fits there whole.
        let rowRoom = width - Metrics.horizontalPadding * 2 - actions - Metrics.columnGap
        // A transition from waiting to sharing must not resize the leased web view.
        let subtitleInRow = !besideActions && phoneStatus == nil && subtitleSize.width <= rowRoom
        var block = message
        if notice > 0 { block += Metrics.lineGap + notice }
        if !subtitleInRow { block += Metrics.lineGap + subtitle }
        // Reserve the space for a path before the click. Changing the viewport
        // height could move the element between selection and review.
        let measured = block
        if !passkeyButton.isHidden { block = max(block, Metrics.buttonHeight) }
        if isPicking, let font = noticeLabel.font {
            let column = ("M" as NSString).size(withAttributes: [.font: font]).width
            let lineCount = 1 + ceil(CGFloat(BrowserPickedElement.selectorLimit) * column / textWidth)
            let extra = ceil(CGFloat(BrowserReactContext.maxDescription) * column / textWidth)
            let lines = min(CGFloat(Self.pickLines), lineCount + extra)
            let reserve = ceil(NSLayoutManager().defaultLineHeight(for: font) * lines) + 4
            block += max(0, reserve - notice)
        }
        let linkRow = isLinkEntryVisible ? Metrics.linkRowGap + Metrics.linkRowHeight : 0
        let height = besideActions
            ? Metrics.verticalPadding * 2 + max(block, Metrics.buttonHeight) + linkRow
            : Metrics.verticalPadding * 2 + block + linkRow + Metrics.stackGap + Metrics.buttonHeight
        return Plan(height: ceil(max(Self.minimumHeight, height)), actionsBesideText: besideActions,
                    subtitleInActionRow: subtitleInRow, textWidth: textWidth, messageHeight: message,
                    noticeHeight: notice, subtitleHeight: subtitle, textBlockHeight: measured,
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

    public override func invalidateIntrinsicContentSize() {
        measured = nil
        super.invalidateIntrinsicContentSize()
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

        var topRegion = plan.actionsBesideText || !passkeyButton.isHidden
            ? max(plan.textBlockHeight, Metrics.buttonHeight) : plan.textBlockHeight
        if !passkeyButton.isHidden {
            place(passkeyButton, NSRect(
                x: textX + plan.textWidth + Metrics.columnGap,
                y: Metrics.verticalPadding + (topRegion - Metrics.buttonHeight) / 2,
                width: passkeyButton.intrinsicContentSize.width, height: Metrics.buttonHeight
            ))
        }
        if isPicking {
            topRegion = plan.height - 2 * Metrics.verticalPadding
                - (plan.actionsBesideText ? 0 : Metrics.stackGap + Metrics.buttonHeight)
        }
        var y = Metrics.verticalPadding + (topRegion - plan.textBlockHeight) / 2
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
            place(linkCloseButton, NSRect(x: linkField.frame.maxX + Metrics.buttonSpacing, y: below,
                                           width: closeWidth, height: Metrics.linkRowHeight))
            place(linkOpenButton, NSRect(x: linkCloseButton.frame.maxX + Metrics.buttonSpacing, y: below,
                                          width: openWidth, height: Metrics.linkRowHeight))
            return
        }

        let actionsY = plan.actionsBesideText
            ? Metrics.verticalPadding + (topRegion - Metrics.buttonHeight) / 2
            : below + Metrics.stackGap
        let buttons = visibleActions
        var spacing = Metrics.buttonSpacing
        if !watchButton.isHidden, buttons.count > 1 {
            // Keep both outer margins when Back, Watch and iPhone all
            // appear in the narrow handoff. Preserve each hit target.
            let room = width - 2 * pad - buttons.reduce(0) { $0 + actionWidth($1) }
            spacing = min(spacing, max(4, floor(room / CGFloat(buttons.count - 1))))
        }
        var x = width - pad
        for button in buttons.reversed() {
            let buttonWidth = actionWidth(button)
            x -= buttonWidth
            place(button, NSRect(x: x, y: actionsY, width: buttonWidth, height: Metrics.buttonHeight))
            x -= spacing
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

    private func subtitle(_ text: String, color: NSColor) {
        subtitleLabel.stringValue = text
        subtitleLabel.toolTip = text
        subtitleLabel.textColor = color
    }

    public func updateLocation(url: URL?) {
        location = url
        if !isShowingLinkError, phoneStatus == nil {
            subtitle(identity, color: BrowserSurface.muted)
            contentChanged()
        }
    }

    func showPhoneStatus(_ status: String?) {
        if let status, status == phoneStatus { return }
        phoneStatus = status
        subtitle(status.map(localStatus) ?? identity,
                 color: status == nil ? BrowserSurface.muted : Self.amberText)
        phoneButton.setLabel(status == nil ? "iPhone" : "Stop sharing")
        phoneButton.toolTip = status == nil ? "Pair your iPhone or share this tab" : "Continue on this Mac (Esc)"
        updateActions()
        contentChanged()
    }

    package func showPhoneMessage(_ text: String) {
        guard isHandoffActive, !isLinkEntryVisible else { return }
        subtitle(localStatus(text), color: Self.amberText)
        contentChanged()
    }

    // The same site can be open in two profiles. Keep the name on this Mac.
    private func localStatus(_ text: String) -> String {
        "\(text) · \(Self.formatSubtitle(profile: profile, url: nil))"
    }

    func beginBrowsing() {
        isHandoffActive = false
        isBrowsing = true
        webAuthnNotice = nil
        embeddedSignIn = false
        hideLinkEntry()
        updateMessage("Session tab")
        cancelButton.setLabel("Hide")
        cancelButton.toolTip = "Hide this window (Esc)"
        updateActions()
        contentChanged()
    }

    func beginPicking(message: String?, forPrompt: Bool) {
        hideLinkEntry()
        isPicking = true
        updateMessage(message ?? "Select an element")
        noticeLabel.maximumNumberOfLines = Self.pickLines
        noticeLabel.lineBreakMode = .byCharWrapping
        doneButton.setLabel(forPrompt ? "Use in prompt" : "Send selection")
        doneButton.keyEquivalent = ""
        doneButton.toolTip = forPrompt ? "Add this element to your draft in Vapor" : "Send this element to the agent"
        observeSelection(nil)
    }

    func observeSelection(_ selection: BrowserPickedElement?, hint: String? = nil,
                          react: BrowserReactContext? = nil, unavailable: Bool = false) {
        guard isPicking else { return }
        hasSelection = selection != nil
        reactButton.isEnabled = hasSelection && !unavailable
        reactButton.setLabel(react == nil ? "Add React" : "Remove React")
        reactButton.toolTip = react == nil ? "Look for component names and a source location on this page" :
            "Keep only the element description and selector"
        noticeLabel.textColor = selection == nil ? BrowserSurface.muted : BrowserSurface.ink
        if let selection {
            let detail = unavailable ? "No named React components found." : react?.description
            noticeLabel.stringValue = [selection.summary, selection.selector, detail].compactMap { $0 }.joined(separator: "\n")
        } else {
            noticeLabel.stringValue = hint ?? "Click an element to review it.\nUse the arrow keys to move and Space to select."
        }
        updateActions()
        contentChanged()
    }

    public func beginHandoff(message: String) {
        isBrowsing = false
        isHandoffActive = true
        webAuthnNotice = nil
        embeddedSignIn = false
        updateMessage(message)
        doneButton.setLabel("Return to agent")
        doneButton.toolTip = "Return control to the agent and keep this page open (⌘↩)"
        cancelButton.setLabel("Cancel")
        cancelButton.toolTip = "Cancel handoff and hide this window (Esc)"
        updateActions()
        contentChanged()
    }

    public func finishHandoff(status: String) {
        isHandoffActive = false
        isBrowsing = false
        onPasskeyOffersEnded?()
        endPasskeyOffer()
        if isPicking {
            isPicking = false
            noticeLabel.maximumNumberOfLines = Self.maxNoticeLines
            hasSelection = false
            noticeLabel.stringValue = Self.webAuthnNotice
            noticeLabel.lineBreakMode = .byWordWrapping
            noticeLabel.textColor = Self.amberText
            doneButton.keyEquivalent = "\r"
        }
        webAuthnNotice = nil
        embeddedSignIn = false
        onPhone = nil
        onMacWatch = nil
        showPhoneStatus(nil)
        hideLinkEntry()
        returned = status == "done"
        updateMessage(returned ? "Returned to agent" : "Handoff cancelled")
        doneButton.setLabel(returned ? "Returned" : "Cancelled")
        doneButton.toolTip = nil
        cancelButton.setLabel("Hide")
        cancelButton.toolTip = "Hide this window (Esc)"
        updateActions()
        contentChanged()
    }

    /// Shows why a passkey or security-key request failed, below the agent's instruction so the
    /// instruction stays visible, and points to sign-in methods that work here.
    public func showWebAuthnBlockedNotice(_ notice: PasskeyNotice = .otherDevice) {
        guard !isPicking else { return }
        embeddedSignIn = false
        webAuthnNotice = notice
        updateActions()
        contentChanged()
    }

    // A page can include a passkey frame without making a request. A notice
    // about an actual request always takes precedence over this hint.
    func showEmbeddedSignInHelp(_ show: Bool) {
        guard isHandoffActive, !isPicking, !isWebAuthnBlocked, show != embeddedSignIn else { return }
        embeddedSignIn = show
        updateActions()
        contentChanged()
    }

    /// Clears a previous passkey notice when the main page navigates away.
    public func clearWebAuthnNotice() {
        guard webAuthnNotice != nil || embeddedSignIn else { return }
        embeddedSignIn = false
        webAuthnNotice = nil
        updateActions()
        contentChanged()
    }

    /// The link editor owns the action row until it closes, even when focus moves to the page.
    /// spec[impl ui.action.primary]
    private func updateActions() {
        let editing = isLinkEntryVisible
        let sharing = phoneStatus != nil
        let local = !editing && !sharing
        let active = isHandoffActive && local
        passkeyButton.isHidden = passkeyOffer == nil || !allowsNavigation
        passkeyButton.isEnabled = !passkeyButton.isHidden
        let showNotice = supportsPasskeyOffers && local && !isPicking && passkeyOffer == nil
            && (isWebAuthnBlocked || (embeddedSignIn && allowsNavigation))
        if showNotice, let webAuthnNotice {
            let back = canGoBack && onBack != nil && allowsNavigation && webAuthnNotice == .frame
                ? " Choose Back (⌘[) to return to the previous page." : ""
            noticeLabel.stringValue = Self.noticeText(webAuthnNotice) + back
        } else if showNotice {
            let action = canGoBack && onBack != nil && allowsNavigation
                ? "Try Back (⌘[) for another sign-in option."
                : "If sign-in stalls, reload (⌘R)."
            noticeLabel.stringValue = "A phone QR code needs a passkey request from the site. " + action
                + " If this step repeats, choose Cancel."
        }
        noticeLabel.isHidden = !showNotice && !isPicking
        onNavigationChange?(allowsNavigation)
        backButton.isHidden = !canGoBack || onBack == nil || !allowsNavigation
        backButton.isEnabled = !backButton.isHidden
        openExternalButton.isHidden = !showNotice || webAuthnNotice == nil || webAuthnNotice == .needsPerson
        reactButton.isHidden = !isPicking
        phoneButton.isHidden = onPhone == nil || !isHandoffActive || isPicking || editing || !openExternalButton.isHidden
        watchButton.isHidden = onMacWatch == nil || phoneButton.isHidden || sharing
        phoneButton.keyEquivalent = sharing ? "\u{1b}" : ""
        phoneButton.keyEquivalentModifierMask = []
        openLinkButton.isHidden = isPicking || (!active && !isBrowsing) || editing
        openLinkButton.isEnabled = !openLinkButton.isHidden
        doneButton.isHidden = !active
        doneButton.isEnabled = active && (!isPicking || hasSelection)
        cancelButton.isHidden = editing || sharing
        cancelButton.keyEquivalent = editing || sharing ? "" : "\u{1b}"
        linkCloseButton.keyEquivalent = editing ? "\u{1b}" : ""
        for view in [linkField, linkCloseButton, linkOpenButton] as [NSView] { view.isHidden = !editing }
        // spec[impl needs-you.mark.single]
        let needsYou = active || showNotice
        let mark = needsYou ? "hand.raised.fill" : sharing ? "rectangle.on.rectangle" :
            isBrowsing || editing ? "globe" : returned ? "checkmark" : "xmark"
        statusDot.image = NSImage(systemSymbolName: mark, accessibilityDescription: nil)
        statusDot.contentTintColor = needsYou ? Self.amberText : BrowserSurface.muted
        messageLabel.textColor = isHandoffActive ? BrowserSurface.ink : BrowserSurface.muted
        hairline.layer?.backgroundColor = (needsYou ? BrowserSurface.warning : BrowserSurface.rule).cgColor
        layer?.backgroundColor = (needsYou ? BrowserSurface.chrome.blended(withFraction: 0.08, of: BrowserSurface.warning)
            ?? BrowserSurface.chrome : BrowserSurface.chrome).cgColor
    }

    /// A conditional request can arrive before a person opens the tab. Wait without
    /// inspecting saved keys or interrupting whatever the person is doing on the page.
    func offerPasskey(id: UUID = UUID()) async throws {
        guard supportsPasskeyOffers, !Task.isCancelled else { throw PasskeyError.abort }
        guard passkeyOffer == nil else {
            throw PasskeyError.notAllowed("Another passkey request is waiting.")
        }
        let selected = await withTaskCancellationHandler {
            await withCheckedContinuation { (choice: CheckedContinuation<Bool, Never>) in
                guard !Task.isCancelled else { choice.resume(returning: false); return }
                // A valid request supersedes a refusal from an earlier frame.
                webAuthnNotice = nil
                embeddedSignIn = false
                passkeyOffer = (id, choice)
                updateActions()
                contentChanged()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.endPasskeyOffer(id: id)
            }
        }
        guard selected, !Task.isCancelled else { throw PasskeyError.abort }
    }

    func endPasskeyOffer(id: UUID? = nil, selected: Bool = false) {
        guard let offer = passkeyOffer, id == nil || offer.id == id else { return }
        passkeyOffer = nil
        if selected {
            // Another frame can fail while the person considers this offer.
            webAuthnNotice = nil
            embeddedSignIn = false
        }
        updateActions()
        contentChanged()
        offer.choice.resume(returning: selected)
    }

    @objc private func handlePasskeyClick() {
        guard allowsNavigation, !passkeyButton.isHidden else { return }
        endPasskeyOffer(selected: true)
    }

    // MARK: Open link

    /// Shows the link field and focuses it, ready for ⌘V. It reads the clipboard only when the
    /// person pastes, so macOS never asks for clipboard access. `prefill` fills in a web link.
    public func showLinkEntry(prefill: String? = nil) {
        guard (isHandoffActive || isBrowsing), !isPicking, phoneStatus == nil else { return }
        if !isLinkEntryVisible {
            isLinkEntryVisible = true
            linkField.stringValue = prefill.flatMap {
                HandoffLink.parse($0) != nil ? $0.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            } ?? ""
            updateActions()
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
        updateActions()
        linkField.stringValue = ""
        clearLinkError()
        contentChanged()
    }

    /// Opens the typed link in this window. Returns `false` and explains when it is not a web link.
    @discardableResult
    public func submitLink() -> Bool {
        guard isHandoffActive || isBrowsing, isLinkEntryVisible else { return false }
        guard let url = HandoffLink.parse(linkField.stringValue) else {
            isShowingLinkError = true
            linkField.isInvalid = true
            subtitle(Self.invalidLinkMessage, color: Self.amberText)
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
        subtitle(identity, color: BrowserSurface.muted)
        contentChanged()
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

    @objc private func handleBackClick() {
        guard !backButton.isHidden else { return }
        onBack?()
    }

    @objc private func handleOpenExternalClick() {
        guard !openExternalButton.isHidden else { return }
        onOpenExternal?()
    }

    @objc private func handleOpenLinkClick() {
        showLinkEntry()
    }

    @objc private func handleReactClick() {
        guard isPicking, reactButton.isEnabled, !reactButton.isHidden else { return }
        onReact?()
    }

    @objc private func handlePhoneClick() {
        guard !phoneButton.isHidden else { return }
        onPhone?()
    }

    @objc private func handleWatchClick() {
        guard !watchButton.isHidden else { return }
        onMacWatch?()
    }

    @objc private func handleLinkOpenClick() {
        submitLink()
    }

    @objc private func handleLinkCloseClick() {
        hideLinkEntry()
    }

    @objc private func handleDoneClick() {
        guard isHandoffActive, !isLinkEntryVisible, phoneStatus == nil, doneButton.isEnabled else { return }
        onDone?()
    }

    @objc private func handleCancelClick() {
        guard phoneStatus == nil else { return }
        guard !isLinkEntryVisible else { hideLinkEntry(); return }
        if isHandoffActive { onCancel?() } else { onHide?() }
    }

    static func formatSubtitle(profile: String, url: URL?) -> String {
        let name = "profile: \(profile)"
        if url?.isFileURL == true { return "\(name) · Local file" }
        // Two development servers can share a host. Show the origin, never the page contents.
        guard let origin = try? LearnedWorkflow.origin(of: url) else { return name }
        return "\(name) · \(origin)"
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
