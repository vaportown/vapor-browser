// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporViewport

/// Constrain the reading width without moving the scrollbar away from the window edge.
@MainActor
enum HistoryLayout {
    static func inset(_ width: CGFloat) -> CGFloat {
        let margin = width < 560 ? VaporPageMargin.compact : .regular
        return max(margin.rawValue, floor((width - 960) / 2))
    }
}

@MainActor
final class HistoryHeader: NSView {
    private let title = BrowserSurface.label("", size: 17, weight: .semibold)
    private let back = BrowserActionButton(title: "All sessions", variant: .secondary, compact: true)
    private let choices = ["All", "You", "Agents"].map { BrowserActionButton(title: $0, variant: .filter, compact: true) }
    private let filters = NSView()
    private let sources: [HistorySource?] = [nil, .human, .agent]
    var goBack: () -> Void = {}
    var choose: (HistorySource?) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        BrowserSurface.layer(self)
        BrowserSurface.layer(filters, color: BrowserSurface.field, radius: 7)
        filters.setAccessibilityRole(.group)
        filters.setAccessibilityLabel("Filter by visitor")
        filters.layer?.borderColor = BrowserSurface.rule.cgColor
        filters.layer?.borderWidth = 1
        title.setAccessibilityRoleDescription("heading")
        back.translatesAutoresizingMaskIntoConstraints = true
        back.target = self
        back.action = #selector(returnToTimeline)
        for (index, button) in choices.enumerated() {
            button.translatesAutoresizingMaskIntoConstraints = true
            button.target = self
            button.tag = index
            button.action = #selector(filter(_:))
            filters.addSubview(button)
        }
        for view in [title, back, filters] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func returnToTimeline() { goBack() }
    @objc private func filter(_ sender: NSButton) { choose(sources[sender.tag]) }

    func update(screen: BrowserHistoryFeed.Screen, source: HistorySource?) {
        switch screen {
        case .timeline: title.stringValue = "History"
        case .results: title.stringValue = "Search results"
        case .session: title.stringValue = "Session history"
        }
        back.isHidden = screen == .timeline
        if case .session = screen { filters.isHidden = true } else { filters.isHidden = false }
        for (index, button) in choices.enumerated() { button.selected = sources[index] == source }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let leading = HistoryLayout.inset(bounds.width)
        var x = leading
        if !back.isHidden {
            back.frame = NSRect(x: x, y: 10, width: 110, height: 27)
            x += 124
        }
        var end = bounds.width - leading
        if !filters.isHidden {
            var start: CGFloat = 2
            for button in choices {
                let width = max(43, ceil(button.intrinsicContentSize.width))
                button.frame = NSRect(x: start, y: 2, width: width, height: 25)
                start += width + 1
            }
            let width = start + 1
            filters.frame = NSRect(x: end - width, y: 9, width: width, height: 29)
            end -= width + 10
        }
        title.isHidden = end - x < 115
        title.frame = NSRect(x: x, y: 12, width: max(0, end - x), height: 23)
    }
}

extension HistoryIcon {
    @MainActor func image() -> NSImage? {
        guard let provider = CGDataProvider(data: rgba as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let pixels = CGImage(width: Self.side, height: Self.side, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: Self.side * 4, space: space,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return NSImage(cgImage: pixels, size: NSSize(width: 20, height: 20))
    }
}

/// Reused across timeline, local search and session detail rows. The row is
/// one keyboard and accessibility target. Draw its text and icons together
/// so AppKit needn't lay out a separate view and backing layer per label.
@MainActor
final class HistoryPageButton: BrowserListRow {
    override var isFlipped: Bool { false }

    private static func label(_ size: CGFloat, weight: NSFont.Weight = .regular,
                              color: NSColor = BrowserSurface.muted, mono: Bool = false) -> NSTextFieldCell {
        let cell = NSTextFieldCell(textCell: "")
        cell.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        cell.textColor = color
        cell.usesSingleLineMode = true
        cell.lineBreakMode = .byTruncatingTail
        return cell
    }

    private static func symbol(_ name: String, _ color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color]))
    }

    private static let folder = symbol("folder", BrowserSurface.tint)
    private static let arrow = symbol("chevron.right", BrowserSurface.muted)
    private let initial = label(14, weight: .semibold)
    private let name = label(13.5, weight: .medium, color: BrowserSurface.ink)
    private let address = label(11.5, mono: true)
    private let project = label(11, weight: .medium, color: BrowserSurface.tint, mono: true)
    private let purpose = label(12)
    private let time = label(11, mono: true)
    private let visitor = label(11)
    private var icon: NSImage?
    private var tileColor = NSColor.clear
    private var session = false

    override init(activate: @escaping () -> Void) {
        super.init(activate: activate)
        initial.alignment = .center
        address.lineBreakMode = .byTruncatingMiddle
        time.alignment = .right
        visitor.alignment = .right
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(title: String, location: String, source: String?, host: String?, image: NSImage?,
                project: String?, detail: String?, timestamp: String, session: Bool, action: @escaping () -> Void) {
        resetHover()
        activate = action
        name.stringValue = title
        address.stringValue = location
        time.stringValue = timestamp
        visitor.stringValue = source ?? ""
        self.project.stringValue = project ?? ""
        purpose.stringValue = detail ?? ""
        self.session = session
        icon = image
        if image == nil {
            let domain = host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
            initial.stringValue = domain.first.map { String($0).uppercased() } ?? "•"
            // A site monogram is available offline, including for pre-icon history.
            let hue = domain.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
            let color = NSColor(calibratedHue: CGFloat(hue) / 360, saturation: 0.38, brightness: 0.98, alpha: 1)
            initial.textColor = color
            tileColor = color.withAlphaComponent(0.13)
        }
        let text = [title, location, source, project, detail, timestamp].compactMap { $0 }
        setAccessibilityLabel(text.joined(separator: ", "))
        toolTip = text.joined(separator: "\n")
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let tile = NSRect(x: 8, y: floor(bounds.midY) - 14, width: 28, height: 28)
        if let icon {
            icon.draw(in: tile.insetBy(dx: 3, dy: 3))
        } else {
            tileColor.setFill()
            NSBezierPath(roundedRect: tile, xRadius: 7, yRadius: 7).fill()
            initial.draw(withFrame: tile.insetBy(dx: 0, dy: 4), in: self)
        }
        let left: CGFloat = 46
        let top = bounds.height - 8
        let right = bounds.width - (session ? 27 : 9)
        if session {
            Self.arrow?.draw(in: NSRect(x: right + 7, y: floor(bounds.midY) - 6, width: 10, height: 12))
        }
        let clockWidth = min(ceil(time.cellSize.width) + 4, bounds.width * 0.42)
        time.draw(withFrame: NSRect(x: right - clockWidth, y: top - 17, width: clockWidth, height: 15), in: self)
        name.draw(withFrame: NSRect(x: left, y: top - 18, width: max(0, right - left - clockWidth - 10), height: 18), in: self)
        let visitorWidth = min(ceil(visitor.cellSize.width) + 4, bounds.width * 0.30)
        visitor.draw(withFrame: NSRect(x: right - visitorWidth, y: top - 36, width: visitorWidth, height: 15), in: self)
        address.draw(withFrame: NSRect(x: left, y: top - 37, width: max(0, right - left - visitorWidth - 10), height: 16), in: self)
        var start = left
        if !project.stringValue.isEmpty {
            Self.folder?.draw(in: NSRect(x: left, y: top - 54, width: 13, height: 13))
            let width = min(ceil(project.cellSize.width) + 4, bounds.width * 0.34)
            project.draw(withFrame: NSRect(x: left + 17, y: top - 56, width: width, height: 16), in: self)
            start += width + 28
        }
        if !purpose.stringValue.isEmpty {
            purpose.draw(withFrame: NSRect(x: start, y: top - 56, width: max(0, right - start), height: 16), in: self)
        }
    }
}
