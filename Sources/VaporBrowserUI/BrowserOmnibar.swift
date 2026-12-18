// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore

enum BrowserOmnibar {
    static let suggestionLimit = 7

    enum Destination: Equatable {
        case web(String)
        case history(String)
        case page(URL)
        case invalid
    }
    struct Suggestion: Equatable {
        let icon: String
        let title: String
        let detail: String?
        let destination: Destination
        var site: HistoryIcon.Scope?
        var host: String?
    }

    static func destination(for raw: String, preferHistory: Bool) -> Destination {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .invalid }
        let first = text.prefix { !"/?#".contains($0) }
        let port = first.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).last
        let hasPort = first.contains(":") && port?.isEmpty == false && port?.allSatisfy(\.isNumber) == true
        let explicitScheme = text.range(of: #"^[a-zA-Z][a-zA-Z0-9+.\-]*:"#, options: .regularExpression) != nil && !hasPort
        let looksLikeHost = first.contains(".") || first == "localhost" || first.hasPrefix("[") || hasPort || (!first.isEmpty && text.hasPrefix(first + "/"))
        if explicitScheme || (!text.contains(where: \.isWhitespace) && looksLikeHost) {
            let localHost = first == "localhost" || first.hasPrefix("localhost:") || first.hasPrefix("127.") || first.hasPrefix("[::1]")
            let qualified = explicitScheme ? text : (localHost ? "http://" : "https://") + text
            guard let url = URL(string: qualified), accepts(url) else { return .invalid }
            return .page(url)
        }
        return preferHistory ? .history(text) : .web(text)
    }

    static func accepts(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty, !host.contains(where: \.isWhitespace),
              components.user == nil, components.password == nil else { return false }
        return true
    }

    static func webSearch(_ query: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "duckduckgo.com"
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        return components.url
    }

    static func options(text: String, preferHistory: Bool, visits: [HistoryVisit]) -> [Suggestion] {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [Suggestion] = []
        func add(_ kind: Destination) {
            switch kind {
            case .page(let url):
                result.append(Suggestion(icon: "arrow.turn.down.right", title: "Open " + url.absoluteString, detail: nil, destination: kind))
            case .history:
                result.append(Suggestion(icon: "clock.arrow.circlepath", title: "Search browsing history", detail: input, destination: kind))
            case .web:
                result.append(Suggestion(icon: "magnifyingglass", title: "Search DuckDuckGo", detail: input, destination: kind))
            case .invalid: break
            }
        }
        var seen = Set<URL>()
        if !input.isEmpty {
            let primary = destination(for: input, preferHistory: preferHistory)
            guard primary != .invalid else { return [] }
            if case .page(let url) = primary { add(primary); seen.insert(url) }
            if preferHistory { add(.history(input)); add(.web(input)) }
            else { add(.web(input)); add(.history(input)) }
        }
        for visit in visits {
            guard let url = URL(string: visit.url), accepts(url), seen.insert(url).inserted else { continue }
            result.append(Suggestion(icon: "clock", title: visit.title.isEmpty ? visit.url : visit.title,
                                     detail: visit.url, destination: .page(url), site: HistoryIcon.Scope(visit), host: url.host))
            if result.count >= suggestionLimit { break }
        }
        return result
    }
}

@MainActor
final class BrowserSuggestionView: NSView {
    private let scroll = BrowserSurface.scrollView()
    private let list = NSStackView()
    private var rows: [BrowserListRow] = []
    private var capacity = 7
    private lazy var menuHeight = heightAnchor.constraint(equalToConstant: 8)
    private var revealAfterLayout = false
    private(set) var options: [BrowserOmnibar.Suggestion] = []
    private(set) var activeIndex = 0
    var choose: (BrowserOmnibar.Destination) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 1
        BrowserSurface.layer(list)
        addSubview(scroll)
        scroll.documentView = list
        scroll.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            menuHeight,
        ])
        BrowserSurface.layer(self, color: BrowserSurface.raised, radius: 8)
        layer?.borderColor = BrowserSurface.rule.cgColor
        layer?.borderWidth = 1
        setAccessibilityLabel("Address suggestions")
        isHidden = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Keep complete rows in a short window and allow pointer and keyboard scrolling.
    func fit(below field: NSView) {
        guard let root = superview, root.bounds.height > 0 else { return }
        let frame = field.convert(field.bounds, to: root)
        let room = root.isFlipped ? root.bounds.maxY - frame.maxY : frame.minY - root.bounds.minY
        let height = room - 16
        let limit = max(1, Int((height + list.spacing) / (BrowserListRow.compactHeight + list.spacing)))
        guard capacity != limit else { return }
        capacity = limit
        fitRows()
    }

    private func fitRows() {
        let count = min(capacity, options.count)
        menuHeight.constant = 8 + CGFloat(count) * BrowserListRow.compactHeight + CGFloat(max(0, count - 1)) * list.spacing
        revealAfterLayout = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard revealAfterLayout, options.indices.contains(activeIndex) else { return }
        revealAfterLayout = false
        rows[activeIndex].scrollToVisible(rows[activeIndex].bounds)
    }

    func update(_ newOptions: [BrowserOmnibar.Suggestion], preservingSelection: Bool = false) {
        let old = options
        if preservingSelection {
            // Another window can record visits between queries. Fill vacant
            // rows without moving a Return or click target under the person.
            for option in newOptions where options.count < BrowserOmnibar.suggestionLimit {
                if !options.contains(where: { $0.destination == option.destination }) { options.append(option) }
            }
            guard options.count != old.count else { return }
        } else {
            options = newOptions
            activeIndex = 0
        }
        // Keep at most seven controls while typing. History can arrive in two
        // passes. An action always reads the destination currently on screen.
        for (index, option) in options.enumerated() {
            if index == rows.count {
                let row = BrowserListRow(icon: option.icon, title: option.title, subtitle: option.detail, compact: true) { [weak self] in
                    guard let self, self.options.indices.contains(index) else { return }
                    self.choose(self.options[index].destination)
                }
                list.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
                rows.append(row)
                if option.site != nil { row.setSiteTile(.monogram(SiteMonogram(host: option.host))) }
            } else if !old.indices.contains(index) || old[index] != option {
                rows[index].updateLabels(icon: option.icon, title: option.title, subtitle: option.detail)
                // A visited site shows its monogram until the cached icon arrives.
                if option.site != nil { rows[index].setSiteTile(.monogram(SiteMonogram(host: option.host))) }
                rows[index].isHidden = false
            }
        }
        for (index, row) in rows.enumerated() {
            let selected = index == activeIndex && !options.isEmpty
            if row.selected != selected { row.selected = selected }
            if index >= options.count && !row.isHidden { row.isHidden = true }
        }
        if options.isEmpty {
            for row in rows {
                row.activate = {}
                list.removeArrangedSubview(row)
                row.removeFromSuperview()
            }
            rows.removeAll()
        }
        fitRows()
        isHidden = options.isEmpty
    }

    func showIcons(_ icons: [HistoryIcon.Scope: HistoryIcon]) {
        for (index, option) in options.enumerated() {
            if let site = option.site, let icon = icons[site] { rows[index].setSiteTile(SiteIconTile.Content(icon: icon, host: option.host)) }
        }
    }

    func move(_ delta: Int) {
        guard !options.isEmpty else { return }
        rows[activeIndex].selected = false
        activeIndex = (activeIndex + delta % options.count + options.count) % options.count
        rows[activeIndex].selected = true
        rows[activeIndex].scrollToVisible(rows[activeIndex].bounds)
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }

    var active: BrowserOmnibar.Destination? { isHidden || options.isEmpty ? nil : options[activeIndex].destination }
}
