import AppKit

/// A host-controlled, single-use decision attached to the tab's native window. Only an action
/// from this sheet's current approval button resolves true.
@MainActor
public final class WorkflowPrompt: NSObject {
    private struct Pending {
        let id: UUID
        let parent: NSWindow
        let sheet: NSPanel
        let answer: CheckedContinuation<Bool, Never>
    }
    private var pending: Pending?

    public override init() { super.init() }

    /// The caller supplies the complete human-readable scope and intended action. A summary
    /// too large to display in full fails closed rather than granting a truncated request.
    public func ask(in window: NSWindow, title: String, detail: String, accept: String) async -> Bool {
        guard pending == nil, window.attachedSheet == nil, window.isVisible, !window.isMiniaturized,
              Self.isPlain(title, maxBytes: 96), Self.isPlain(detail, maxBytes: 2048, multiline: true),
              Self.isPlain(accept, maxBytes: 32),
              let sheet = makeSheet(in: window, title: title, detail: detail, accept: accept)
        else { return false }

        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                guard !Task.isCancelled else { answer.resume(returning: false); return }
                pending = Pending(id: id, parent: window, sheet: sheet, answer: answer)
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(windowClosing), name: NSWindow.willCloseNotification, object: window)
                center.addObserver(self, selector: #selector(windowClosing), name: NSWindow.willCloseNotification, object: sheet)
                center.addObserver(self, selector: #selector(windowClosing), name: NSWindow.didMiniaturizeNotification, object: window)
                window.beginSheet(sheet) { [weak self] _ in
                    self?.finish(id: id, accepted: false)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id: id, accepted: false) }
        }
    }

    public func cancel() {
        if let id = pending?.id { finish(id: id, accepted: false) }
    }

    private func finish(id: UUID, accepted: Bool) {
        guard let active = pending, active.id == id else { return }
        pending = nil
        NotificationCenter.default.removeObserver(self)
        if active.parent.attachedSheet === active.sheet {
            active.parent.endSheet(active.sheet, returnCode: accepted ? .OK : .cancel)
        }
        active.sheet.orderOut(nil)
        active.answer.resume(returning: accepted)
    }

    @objc private func windowClosing(_ notification: Notification) { cancel() }

    @objc private func acceptClicked(_ sender: NSButton) {
        guard let active = pending, sender.window === active.sheet else { return }
        guard active.sheet.sheetParent === active.parent, active.parent.isVisible, !active.parent.isMiniaturized
        else { cancel(); return }
        finish(id: active.id, accepted: true)
    }

    @objc private func cancelClicked(_ sender: NSButton) {
        if let active = pending, sender.window === active.sheet { finish(id: active.id, accepted: false) }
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

    private func makeSheet(in parent: NSWindow, title: String, detail: String, accept: String) -> NSPanel? {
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

        let approveButton = HandoffActionButton(title: accept, font: font, textColor: .black,
            backgroundColor: NSColor(srgbRed: 0.95, green: 0.47, blue: 0.27, alpha: 1),
            hoverBackgroundColor: NSColor(srgbRed: 1, green: 0.54, blue: 0.33, alpha: 1),
            highlightedBackgroundColor: NSColor(srgbRed: 0.89, green: 0.41, blue: 0.23, alpha: 1))
        approveButton.target = self
        approveButton.action = #selector(acceptClicked)

        let actions = NSStackView(views: [cancelButton, approveButton])
        actions.spacing = 10
        let column = NSStackView(views: [heading, body, actions])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 12
        column.setCustomSpacing(18, after: body)
        column.translatesAutoresizingMaskIntoConstraints = false

        let size = NSSize(width: width, height: ceil(column.fittingSize.height) + 2 * inset)
        guard actions.fittingSize.width <= labelWidth, size.height <= min(460, parent.frame.height - 48) else { return nil }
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
