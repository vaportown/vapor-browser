// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore

enum BrowserOmnibar {
    enum Destination: Equatable {
        case web(String)
        case history(String)
        case page(URL)
        case invalid
    }
    struct Suggestion {
        let icon: String
        let title: String
        let detail: String?
        let destination: Destination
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
            if case .page(let url) = primary { add(primary); seen.insert(url) }
            if primary != .invalid {
                if preferHistory { add(.history(input)); add(.web(input)) }
                else { add(.web(input)); add(.history(input)) }
            }
        }
        for visit in visits {
            guard let url = URL(string: visit.url), accepts(url), seen.insert(url).inserted else { continue }
            result.append(Suggestion(icon: "clock", title: visit.title.isEmpty ? visit.url : visit.title, detail: visit.url, destination: .page(url)))
            if result.count >= 7 { break }
        }
        return result
    }
}

@MainActor
final class BrowserSuggestionView: NSStackView {
    private var rows: [BrowserListRow] = []
    private(set) var options: [BrowserOmnibar.Suggestion] = []
    private(set) var activeIndex = 0
    var choose: (BrowserOmnibar.Destination) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 1
        edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        BrowserSurface.layer(self, color: BrowserSurface.raised, radius: 8)
        layer?.borderColor = BrowserSurface.rule.cgColor
        layer?.borderWidth = 1
        setAccessibilityLabel("Address suggestions")
        isHidden = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ newOptions: [BrowserOmnibar.Suggestion], preservingSelection: Bool = false) {
        let previous = preservingSelection && options.indices.contains(activeIndex) ? options[activeIndex].destination : nil
        for row in rows { removeArrangedSubview(row); row.removeFromSuperview() }
        rows = []
        options = newOptions
        activeIndex = newOptions.firstIndex(where: { $0.destination == previous }) ?? 0
        for (index, option) in options.enumerated() {
            let row = BrowserListRow(icon: option.icon, title: option.title, subtitle: option.detail, compact: true) { [weak self] in self?.choose(option.destination) }
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor, constant: -8).isActive = true
            row.selected = index == activeIndex
            rows.append(row)
        }
        isHidden = options.isEmpty
    }

    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        rows[activeIndex].selected = false
        activeIndex = (activeIndex + delta + rows.count) % rows.count
        rows[activeIndex].selected = true
        NSAccessibility.post(element: rows[activeIndex], notification: .selectedChildrenChanged)
    }

    var active: BrowserOmnibar.Destination? { isHidden || options.isEmpty ? nil : options[activeIndex].destination }
}
