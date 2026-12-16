// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit

extension BrowserPickedElement {
    var summary: String {
        [tag, role == tag ? nil : role, label].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Consume pointer and keyboard input above WebKit. The page never receives a
/// click and cannot approve an element through a DOM event.
/// spec[impl ui.design.shared-language]
@MainActor
final class BrowserElementPicker: NSView {
    private let document: ElementPickDocument
    private let page: WKWebView
    private let footer: HandoffFooterView
    private let outline = NSView()
    private let badge = NSView()
    private let caption = BrowserSurface.label("", size: 12, weight: .medium, mono: true)
    private let crosshair = NSView()
    private var tracking: NSTrackingArea?
    private var ready = false
    private var working = false
    private var pending: (point: CGPoint, pin: Bool)?
    private var generation = 0
    private var pinning = false
    private var approving = false
    private var inspecting = false
    private(set) var react: BrowserReactContext?
    private var keyboardPoint: CGPoint?
    private(set) var hovered: ElementPickDocument.Hit?
    private(set) var selected: ElementPickDocument.Hit?
    var onFinish: ((BrowserPickedElement?) -> Void)?

    init(page: WKWebView, footer: HandoffFooterView) throws {
        document = try ElementPickDocument(page)
        self.page = page
        self.footer = footer
        super.init(frame: .zero)
        BrowserSurface.layer(self)
        layer?.masksToBounds = true
        BrowserSurface.layer(outline, color: BrowserSurface.tint.withAlphaComponent(0.10), radius: 4)
        outline.layer?.borderWidth = 2
        outline.layer?.borderColor = BrowserSurface.tint.cgColor
        BrowserSurface.layer(badge, color: BrowserSurface.chrome, radius: 5)
        BrowserSurface.layer(caption)
        BrowserSurface.layer(crosshair, color: BrowserSurface.tint, radius: 5)
        crosshair.layer?.borderWidth = 2
        crosshair.layer?.borderColor = BrowserSurface.ink.cgColor
        badge.addSubview(caption)
        for view in [outline, badge, crosshair] {
            view.isHidden = true
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Select an element")
        setAccessibilityHelp("Move with the arrow keys. Press Space to select and Tab to review.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func install(in parent: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(self, positioned: .above, relativeTo: page)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: page.topAnchor), bottomAnchor.constraint(equalTo: page.bottomAnchor),
            leadingAnchor.constraint(equalTo: page.leadingAnchor), trailingAnchor.constraint(equalTo: page.trailingAnchor),
        ])
        parent.layoutSubtreeIfNeeded()
        window?.makeFirstResponder(self)
        footer.onReact = { [weak self] in self?.toggleReact() }
        Task { @MainActor [weak self] in
            guard let self, onFinish != nil else { return }
            do {
                try await document.start()
                guard onFinish != nil else { document.stop(); return }
                ready = true
                runPending()
            } catch { onFinish?(nil) }
        }
    }

    func stop() {
        footer.onReact = nil
        onFinish = nil
        pending = nil
        document.stop()
        removeFromSuperview()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard selected == nil, !pinning else { return }
        keyboardPoint = nil
        point(at: convert(event.locationInWindow, from: nil), pin: false)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        keyboardPoint = nil
        point(at: convert(event.locationInWindow, from: nil), pin: true)
    }

    override func mouseExited(with event: NSEvent) {
        if selected == nil && !pinning { reset() }
    }

    override func scrollWheel(with event: NSEvent) {
        guard !approving else { return }
        reset()
        // Forward the person's wheel event so nested scroll views keep working.
        page.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancelOperation(nil)
        case 48:
            window?.makeFirstResponder(footer.doneButton.isEnabled ? footer.doneButton : footer.cancelButton)
        case 49:
            if let p = keyboardPoint { point(at: p, pin: true) }
            else if let rect = hovered?.frame(in: bounds.size) {
                point(at: CGPoint(x: rect.midX, y: rect.midY), pin: true)
            }
        case 123...126:
            guard !approving, !pinning else { return }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 40 : 8
            var p = keyboardPoint ?? CGPoint(x: bounds.midX, y: bounds.midY)
            switch event.keyCode {
            case 123: p.x -= step
            case 124: p.x += step
            case 125: p.y += step
            default: p.y -= step
            }
            p.x = max(0, min(p.x, bounds.width - 1))
            p.y = max(0, min(p.y, bounds.height - 1))
            if selected != nil { reset() }
            keyboardPoint = p
            point(at: p, pin: false)
        default: break
        }
    }

    override func cancelOperation(_ sender: Any?) { onFinish?(nil) }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = bounds.size != newSize
        super.setFrameSize(newSize)
        if ready && changed { reset() }
    }

    /// Collapse motion while WebKit is busy. A click supersedes hover, and
    /// leaving the view or resizing it invalidates any reply in flight.
    private func point(at point: CGPoint, pin: Bool) {
        guard bounds.contains(point), !approving, onFinish != nil else { return }
        if selected != nil { reset() }
        if pin {
            generation &+= 1
            pinning = true
        }
        pending = (CGPoint(x: point.x / bounds.width, y: point.y / bounds.height), pin)
        if keyboardPoint != nil {
            crosshair.frame = CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)
        }
        crosshair.isHidden = keyboardPoint == nil
        runPending()
    }

    private func runPending() {
        guard ready, !working, pending != nil else { return }
        working = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { working = false }
            while let next = pending, onFinish != nil {
                pending = nil
                let request = generation
                do {
                    let hit = try await document.sample(at: next.point, pin: next.pin)
                    guard onFinish != nil, request == generation else { continue }
                    if next.pin {
                        pinning = false
                        selected = hit
                        footer.observeSelection(hit?.element, hint: "Choose a visible element outside an input field.")
                    }
                    show(hit)
                } catch { onFinish?(nil) }
            }
        }
    }

    private var canApprove: Bool {
        guard let window, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
              page.window === window, !page.isHiddenOrHasHiddenAncestor else { return false }
        return onFinish != nil
    }

    private func toggleReact() {
        guard !approving, !pinning, !inspecting, let selected, canApprove else { return }
        if react != nil {
            react = nil
            footer.observeSelection(selected.element)
            return
        }
        let request = generation
        inspecting = true
        footer.reactButton.isEnabled = false
        footer.doneButton.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await document.inspectReact(for: selected)
                guard onFinish != nil, request == generation else { return }
                guard canApprove else { reset(); return }
                inspecting = false
                react = result
                footer.observeSelection(selected.element, react: result, unavailable: result == nil)
            } catch {
                failedInspection(error, request: request)
            }
        }
    }

    func approve() {
        guard !approving, !pinning, !inspecting, let selected, canApprove else { return }
        approving = true
        footer.doneButton.isEnabled = false
        let request = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { approving = false }
            do {
                let reviewed = react
                if let reviewed {
                    let latest = try await document.inspectReact(for: selected)
                    guard onFinish != nil, request == generation else { return }
                    guard latest == reviewed else {
                        reset(hint: "The React components changed. Select the element again.")
                        return
                    }
                }
                let current = try await document.approved()
                guard onFinish != nil, request == generation else { return }
                guard canApprove, current == selected else {
                    reset(hint: "The element changed. Select it again.")
                    return
                }
                let element = selected.element
                onFinish?(try BrowserPickedElement(tag: element.tag, role: element.role, selector: element.selector,
                                                   label: element.label, react: reviewed))
            } catch {
                failedInspection(error, request: request)
            }
        }
    }

    private func failedInspection(_ error: Error, request: Int) {
        guard onFinish != nil, request == generation else { return }
        if error is ElementPickDocument.StaleSelection {
            reset(hint: "The element changed. Select it again.")
        } else {
            onFinish?(nil)
        }
    }

    private func reset(hint: String? = nil) {
        generation &+= 1
        pinning = false
        inspecting = false
        react = nil
        pending = nil
        if selected != nil {
            selected = nil
            footer.observeSelection(nil, hint: hint)
        }
        keyboardPoint = nil
        crosshair.isHidden = true
        show(nil)
    }

    private func show(_ hit: ElementPickDocument.Hit?) {
        guard hovered != hit else { return }
        hovered = hit
        setAccessibilityValue(hit?.element.summary)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        outline.isHidden = hit == nil
        badge.isHidden = hit == nil
        guard let hit else { return }
        let rect = hit.frame(in: bounds.size)
        outline.frame = rect.insetBy(dx: -1, dy: -1)
        caption.stringValue = hit.element.summary
        caption.sizeToFit()
        caption.setFrameOrigin(NSPoint(x: 9, y: 5))
        let size = CGSize(width: caption.frame.width + 18, height: caption.frame.height + 10)
        let y = rect.minY > size.height + 10 ? rect.minY - size.height - 6 : rect.maxY + 6
        let x = rect.minX + size.width + 4 <= bounds.width ? rect.minX : rect.maxX - size.width
        badge.frame = CGRect(origin: CGPoint(x: max(4, min(x, bounds.width - size.width - 4)),
                                             y: min(y, bounds.height - size.height - 4)), size: size)
    }
}
