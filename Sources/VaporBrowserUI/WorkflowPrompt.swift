// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit

/// A host-controlled, single-use decision attached to the tab's native window. Only an action
/// from this sheet's current approval button resolves true (or, for `choose`, that option's index).
@MainActor
public final class WorkflowPrompt: NSObject {
    private struct Pending {
        let id: UUID
        let parent: NSWindow
        let sheet: NSPanel
        let answer: CheckedContinuation<Int?, Never>
        var armed: Bool
    }
    private var pending: Pending?

    public override init() { super.init() }

    /// The caller supplies the complete human-readable scope and intended action. A summary
    /// too large to display in full fails closed rather than granting a truncated request.
    ///
    /// With `armAfter`, the approval buttons stay disabled until the sheet has been on screen
    /// that long, so a click aimed at the page underneath cannot land on them.
    public func ask(in window: NSWindow, title: String, detail: String, accept: String, armAfter: Duration? = nil) async -> Bool {
        guard Self.isPlain(accept, maxBytes: 32) else { return false }
        return await present(in: window, title: title, detail: detail, options: [accept], armAfter: armAfter) == 0
    }

    /// Offers up to six options, one button each, plus Cancel. Returns the chosen index, or nil
    /// when the person cancels, the window closes, or the task is cancelled.
    public func choose(in window: NSWindow, title: String, detail: String, options: [String], armAfter: Duration? = nil) async -> Int? {
        guard (2...6).contains(options.count), options.allSatisfy({ Self.isPlain($0, maxBytes: 160) }) else { return nil }
        return await present(in: window, title: title, detail: detail, options: options, armAfter: armAfter)
    }

    /// Holds a sheet with a cancel button while the caller runs a task.
    func wait(in window: NSWindow, title: String, detail: String, accessory: NSView, didShow: () -> Void) async {
        _ = await present(in: window, title: title, detail: detail, options: [], armAfter: nil, accessory: accessory, didShow: didShow)
    }

    /// Whether the open sheet's approval buttons accept clicks yet.
    public var isArmed: Bool { pending?.armed ?? false }

    private func present(
        in window: NSWindow, title: String, detail: String, options: [String], armAfter: Duration?,
        accessory: NSView? = nil, didShow: () -> Void = {}
    ) async -> Int? {
        guard pending == nil, window.attachedSheet == nil, window.isVisible, !window.isMiniaturized,
              Self.isPlain(title, maxBytes: 96), Self.isPlain(detail, maxBytes: 2048, multiline: true),
              let sheet = makeSheet(in: window, title: title, detail: detail, options: options, accessory: accessory)
        else { return nil }

        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                guard !Task.isCancelled else { answer.resume(returning: nil); return }
                pending = Pending(id: id, parent: window, sheet: sheet, answer: answer, armed: armAfter == nil)
                if armAfter != nil { setApprovalsEnabled(false, in: sheet) }
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(windowClosing), name: NSWindow.willCloseNotification, object: window)
                center.addObserver(self, selector: #selector(windowClosing), name: NSWindow.willCloseNotification, object: sheet)
                center.addObserver(self, selector: #selector(windowClosing), name: NSWindow.didMiniaturizeNotification, object: window)
                window.beginSheet(sheet) { [weak self] _ in
                    self?.finish(id: id, choice: nil)
                }
                didShow()
                if let armAfter { arm(id: id, after: armAfter) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id: id, choice: nil) }
        }
    }

    /// Enables the approval buttons once the sheet has stayed attached and on screen for `delay`.
    /// The wait starts again if the window was hidden or minimized when it ended.
    private func arm(id: UUID, after delay: Duration) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, let active = self.pending, active.id == id else { return }
            guard active.sheet.isVisible, active.parent.isVisible, !active.parent.isMiniaturized,
                  active.parent.attachedSheet === active.sheet
            else { self.arm(id: id, after: delay); return }
            self.pending?.armed = true
            self.setApprovalsEnabled(true, in: active.sheet)
        }
    }

    private func setApprovalsEnabled(_ enabled: Bool, in sheet: NSWindow) {
        var stack: [NSView] = sheet.contentView.map { [$0] } ?? []
        while let view = stack.popLast() {
            if let button = view as? NSButton, button.action == #selector(acceptClicked) { button.isEnabled = enabled }
            stack += view.subviews
        }
    }

    public func cancel() {
        if let id = pending?.id { finish(id: id, choice: nil) }
    }

    private func finish(id: UUID, choice: Int?) {
        guard let active = pending, active.id == id else { return }
        pending = nil
        NotificationCenter.default.removeObserver(self)
        if active.parent.attachedSheet === active.sheet {
            active.parent.endSheet(active.sheet, returnCode: choice != nil ? .OK : .cancel)
        }
        active.sheet.orderOut(nil)
        active.answer.resume(returning: choice)
    }

    @objc private func windowClosing(_ notification: Notification) { cancel() }

    @objc private func acceptClicked(_ sender: NSButton) {
        guard let active = pending, sender.window === active.sheet, active.armed else { return }
        guard active.sheet.sheetParent === active.parent, active.parent.isVisible, !active.parent.isMiniaturized
        else { cancel(); return }
        finish(id: active.id, choice: sender.tag)
    }

    @objc private func cancelClicked(_ sender: NSButton) {
        if let active = pending, sender.window === active.sheet { finish(id: active.id, choice: nil) }
    }

    private static func isPlain(_ text: String, maxBytes: Int, multiline: Bool = false) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= maxBytes else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control: return multiline && scalar == "\n"
            case .format, .lineSeparator, .paragraphSeparator: return false
            default: return true
            }
        }
    }

    private func makeSheet(in parent: NSWindow, title: String, detail: String, options: [String], accessory: NSView?) -> NSPanel? {
        let width = min(520, parent.frame.width - 32)
        let inset: CGFloat = 22
        let labelWidth = width - 2 * inset
        guard labelWidth >= 270 else { return nil }

        let heading = NSTextField(wrappingLabelWithString: title)
        heading.font = .monospacedSystemFont(ofSize: 15, weight: .semibold)
        heading.textColor = .white
        let body = NSTextField(wrappingLabelWithString: detail)
        body.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        body.textColor = NSColor(white: 0.88, alpha: 1)
        for label in [heading, body] {
            label.alignment = accessory == nil ? .left : .center
            label.preferredMaxLayoutWidth = labelWidth
            label.lineBreakMode = .byCharWrapping
            label.maximumNumberOfLines = 0
            label.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }

        let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium)
        let cancelButton = HandoffActionButton(title: "Cancel", font: font, textColor: .white,
            backgroundColor: NSColor(white: 0.21, alpha: 1), hoverBackgroundColor: NSColor(white: 0.25, alpha: 1),
            highlightedBackgroundColor: NSColor(white: 0.17, alpha: 1))
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.keyEquivalentModifierMask = []

        let approveButtons = options.enumerated().map { index, title in
            let button = HandoffActionButton(title: title, font: font, textColor: .black,
                backgroundColor: NSColor(srgbRed: 0.95, green: 0.47, blue: 0.27, alpha: 1),
                hoverBackgroundColor: NSColor(srgbRed: 1, green: 0.54, blue: 0.33, alpha: 1),
                highlightedBackgroundColor: NSColor(srgbRed: 0.89, green: 0.41, blue: 0.23, alpha: 1))
            button.tag = index
            button.target = self
            button.action = #selector(acceptClicked)
            return button
        }

        let actions: NSStackView
        var rows: [NSView] = [heading, body]
        if let accessory { rows.append(accessory) }
        if approveButtons.count <= 1 {
            actions = NSStackView(views: [cancelButton] + approveButtons)
        } else {
            // One row per option, then Cancel on its own row.
            let choices = NSStackView(views: approveButtons)
            choices.orientation = .vertical
            choices.alignment = .leading
            choices.spacing = 8
            rows.append(choices)
            actions = NSStackView(views: [cancelButton])
        }
        actions.spacing = 10
        rows.append(actions)
        let column = NSStackView(views: rows)
        column.orientation = .vertical
        column.alignment = accessory == nil ? .leading : .centerX
        column.spacing = 12
        column.setCustomSpacing(18, after: body)
        column.translatesAutoresizingMaskIntoConstraints = false

        let size = NSSize(width: width, height: ceil(column.fittingSize.height) + 2 * inset)
        guard rows.dropFirst(2).allSatisfy({ $0.fittingSize.width <= labelWidth }), size.height <= min(460, parent.frame.height - 48) else { return nil }
        let sheet = WorkflowPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
        sheet.allowsKeyboardFocus = parent.canBecomeKey
        sheet.animationBehavior = .none
        sheet.isReleasedWhenClosed = false
        sheet.title = title
        sheet.setAccessibilityLabel(title)
        let surface = NSView(frame: NSRect(origin: .zero, size: size))
        surface.wantsLayer = true
        surface.layerContentsRedrawPolicy = .onSetNeedsDisplay
        surface.layer?.backgroundColor = NSColor(srgbRed: 30/255, green: 31/255, blue: 34/255, alpha: 1).cgColor
        surface.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
            column.topAnchor.constraint(equalTo: surface.topAnchor, constant: inset),
        ])
        sheet.contentView = surface
        sheet.initialFirstResponder = cancelButton
        sheet.defaultButtonCell = nil
        return sheet
    }
}

@MainActor
private final class WorkflowPanel: NSPanel {
    var allowsKeyboardFocus = true
    override var canBecomeKey: Bool { allowsKeyboardFocus }
    override var canBecomeMain: Bool { false }
}
