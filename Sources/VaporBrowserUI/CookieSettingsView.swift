// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import WebKit

/// The owner's local cookie inventory. Agent-facing protocols never receive cookie records.
@MainActor
public final class CookieSettingsView: NSView, NSTextFieldDelegate {
    private enum Screen { case list, scopes, detail(CookieKey) }
    private var screen: Screen = .list
    private var inventory: ObservedCookies
    private let observations: CookieObservations
    private let isolated: Bool
    private let onOpenSession: (String) -> Void
    private let onOpenWebsite: ((URL) -> Void)?
    private let prompt = WorkflowPrompt()
    private var busy = false
    private var feedback = ""
    private var page = 0
    private let pageSize = 35
    private let masthead = NSStackView()
    private let filter = NSTextField()
    private let summary = BrowserSurface.label("", size: 12, color: BrowserSurface.muted)
    private let scroll = BrowserSurface.scrollView()
    private let list = NSStackView()

    public convenience init(onOpenWebsite: ((URL) -> Void)? = nil, onOpenSession: @escaping (String) -> Void) {
        self.init(store: nil, observations: .shared, onOpenWebsite: onOpenWebsite, onOpenSession: onOpenSession)
    }

    /// A supplied store isolates preview and journey data from production profiles.
    public init(store: WKWebsiteDataStore?, observations: CookieObservations, onOpenWebsite: ((URL) -> Void)? = nil,
                onOpenSession: @escaping (String) -> Void) {
        self.observations = observations
        self.isolated = store != nil
        self.onOpenSession = onOpenSession
        self.onOpenWebsite = onOpenWebsite
        inventory = observations.inventory(scope: .desktop, store: store)
        super.init(frame: .zero)
        setAccessibilityIdentifier("cookie-settings")
        install()
        listen()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func install() {
        BrowserSurface.layer(self, color: BrowserSurface.panel)
        let column = NSStackView()
        column.orientation = .vertical
        column.spacing = 10
        column.alignment = .leading
        masthead.alignment = .centerY
        masthead.spacing = 8
        filter.isBordered = false
        filter.drawsBackground = false
        filter.focusRingType = .none
        let filterFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        filter.font = filterFont
        filter.textColor = BrowserSurface.ink
        filter.placeholderAttributedString = NSAttributedString(
            string: "Filter by site, provider, or cookie name",
            attributes: [.font: filterFont, .foregroundColor: BrowserSurface.muted]
        )
        filter.setAccessibilityLabel("Filter cookies")
        filter.delegate = self
        BrowserSurface.layer(filter, color: BrowserSurface.field, radius: 5)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 3
        [column, list].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(column)
        [masthead, filter, summary, scroll].forEach {
            column.addArrangedSubview($0)
            $0.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(list)
        scroll.documentView = document
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            filter.heightAnchor.constraint(equalToConstant: 28),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            list.topAnchor.constraint(equalTo: document.topAnchor),
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -12)
        ])
    }

    private func listen() {
        inventory.changed = { [weak self] in self?.render() }
        render()
        Task { [inventory] in await inventory.refresh() }
    }

    private func navigate(_ screen: Screen) {
        self.screen = screen
        feedback = ""
        scroll.contentView.scroll(to: .zero)
        render()
    }

    public func controlTextDidChange(_ obj: Notification) { page = 0; render() }

    private func render() {
        let wasFiltering = window?.firstResponder === filter.currentEditor() && filter.currentEditor() != nil
        for stack in [masthead, list] { stack.arrangedSubviews.forEach { $0.removeFromSuperview() } }
        let heading = BrowserSurface.label("Cookies", size: 21, weight: .semibold)
        masthead.addArrangedSubview(heading)
        masthead.addArrangedSubview(NSView())
        filter.isHidden = true
        switch screen {
        case .scopes:
            headerButton("Back", #selector(back))
            summary.stringValue = "Choose a browser or agent profile."
            for scope in observations.availableScopes() {
                row(icon: "person.crop.rectangle", title: scope.title, subtitle: nil,
                    trailing: scope == inventory.scope ? "Selected" : nil) { [weak self] in
                    guard let self else { return }
                    inventory.changed = nil
                    inventory = observations.inventory(scope: scope)
                    page = 0
                    filter.stringValue = ""
                    navigate(.list)
                    listen()
                }
            }
        case .list:
            if !isolated, PhonePasskeyPreference.isAvailable {
                let enabled = PhonePasskeyPreference.isEnabled
                headerButton(enabled ? "Disable phone passkeys" : "Enable phone passkeys", #selector(togglePhonePasskeys))
            }
            let storeButton = headerButton(inventory.scope.title + (isolated ? "" : " ▾"), #selector(chooseStore))
            storeButton.isEnabled = !isolated && !busy
            storeButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            storeButton.cell?.lineBreakMode = .byTruncatingMiddle
            storeButton.toolTip = inventory.scope.title
            let clear = headerButton("Clear all", #selector(clearAll))
            clear.isEnabled = !busy && !inventory.items.isEmpty
            filter.isHidden = false
            let query = filter.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let filtered = inventory.items.filter { item in
                query.isEmpty || [item.key.domain, item.key.name, CookieAttribution(item.key).vendor]
                    .contains { $0.localizedCaseInsensitiveContains(query) }
            }
            let total = inventory.items.reduce(0) { $0 + $1.count }
            page = min(page, max(0, (filtered.count - 1) / pageSize))
            let from = page * pageSize
            let until = min(filtered.count, from + pageSize)
            if feedback.isEmpty {
                if !inventory.ready { summary.stringValue = "Reading this cookie store…" }
                else if total == 0 { summary.stringValue = "This store has no cookies." }
                else if !query.isEmpty { summary.stringValue = "\(filtered.count) matching entries · \(total) cookies in this store" }
                else { summary.stringValue = "\(total) \(total == 1 ? "cookie" : "cookies") in this store" }
            } else { summary.stringValue = feedback }
            for item in filtered[from..<until] {
                let attribution = CookieAttribution(item.key)
                let subtitle = [item.key.domain, attribution.vendor == item.key.host ? nil : attribution.vendor,
                                item.count > 1 ? "\(item.count) matching entries" : nil].compactMap { $0 }.joined(separator: "  ·  ")
                row(icon: "circle.grid.2x2", title: item.key.name, subtitle: subtitle, trailing: "›") { [weak self] in
                    self?.navigate(.detail(item.key))
                }
            }
            if page > 0 { row(icon: "chevron.up", title: "Previous cookies", subtitle: nil) { [weak self] in self?.turnPage(-1) } }
            if until < filtered.count { row(icon: "chevron.down", title: "More cookies", subtitle: nil) { [weak self] in self?.turnPage(1) } }
        case .detail(let key):
            headerButton("All cookies", #selector(back))
            summary.stringValue = feedback.isEmpty ? inventory.scope.title : feedback
            if let item = inventory.items.first(where: { $0.key == key }) { detail(item) }
            else { paragraph("This cookie is no longer in the selected store.") }
        }
        if wasFiltering, !filter.isHidden, filter.currentEditor() == nil { window?.makeFirstResponder(filter) }
    }

    private func detail(_ item: CookieItem) {
        let source = CookieAttribution(item.key)
        paragraph(item.key.name, size: 18, strong: true)
        paragraph(source.purpose, size: 14)
        group("Website", item.key.domain)
        group("Likely provider", source.vendor + " · " + source.basis)
        group("Path", item.key.path)
        if item.key.reviewUsesReference { group("Cookie reference", item.key.fingerprint) }
        if item.count == 1 {
            let scope = item.secure ? "HTTPS only" : "HTTP or HTTPS"
            let access = item.httpOnly ? "Hidden from page scripts (HttpOnly)" : "Accessible to page scripts"
            group("Access", scope + " · " + access)
            group("SameSite", item.sameSite ?? "Unspecified")
            group("Expires", item.sessionOnly ? "When the browsing session ends" : item.expires?.formatted(date: .abbreviated, time: .standard) ?? "Unspecified")
        } else {
            group("Matching cookies", "\(item.count) share this name, domain and path. WebKit does not distinguish them for individual removal.")
        }
        if let origin = item.origin {
            let observed = origin.firstSeen.formatted(date: .abbreviated, time: .standard)
            var info = observed + (origin.inBaseline ? " · Already present when observation began." : " · First noticed by Vapor.")
            if !inventory.saved { info += " Observation history could not be saved." }
            group("First observed", info + " WebKit supplies no creation time.")
            if item.count == 1, let visit = origin.visit {
                row(icon: "clock.arrow.circlepath", title: "Open matching session", subtitle: visit.host + " was open when first observed.", trailing: "›") { [weak self] in
                    self?.onOpenSession(visit.sessionID)
                }
            }
        }
        if let onOpenWebsite, let address = item.key.website {
            row(icon: "globe", title: "Open website", subtitle: address.absoluteString, trailing: "›") { onOpenWebsite(address) }
        }
        if item.count == 1 {
            let remove = button("Remove cookie", #selector(removeSelected))
            remove.isEnabled = !busy
            list.addArrangedSubview(remove)
        }
    }

    private func paragraph(_ text: String, size: CGFloat = 13, strong: Bool = false) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size, weight: strong ? .semibold : .regular)
        label.textColor = strong ? BrowserSurface.ink : BrowserSurface.muted
        list.addArrangedSubview(label)
        label.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        list.setCustomSpacing(strong ? 4 : 12, after: label)
    }

    private func group(_ heading: String, _ value: String) { paragraph(heading, strong: true); paragraph(value) }

    private func row(icon: String, title: String, subtitle: String?, trailing: String? = nil, action: @escaping () -> Void) {
        let row = BrowserListRow(icon: icon, title: title, subtitle: subtitle, trailing: trailing, activate: action)
        list.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }

    @objc private func togglePhonePasskeys() {
        PhonePasskeyPreference.isEnabled.toggle()
        render()
    }

    @discardableResult
    private func headerButton(_ title: String, _ action: Selector) -> HandoffActionButton {
        let item = button(title, action)
        masthead.addArrangedSubview(item)
        return item
    }

    private func button(_ title: String, _ action: Selector) -> HandoffActionButton {
        let button = HandoffActionButton(title: title, font: .systemFont(ofSize: 12, weight: .medium),
                                        textColor: BrowserSurface.ink, backgroundColor: BrowserSurface.raised,
                                        hoverBackgroundColor: BrowserSurface.hover, highlightedBackgroundColor: BrowserSurface.selected,
                                        horizontalPadding: 9, minHeight: 27)
        button.target = self
        button.action = action
        button.setAccessibilityLabel(title)
        return button
    }

    private func turnPage(_ by: Int) { page += by; scroll.contentView.scroll(to: .zero); render() }
    @objc private func back() { navigate(.list) }
    @objc private func chooseStore() { navigate(.scopes) }

    @objc private func removeSelected() {
        guard case .detail(let key) = screen else { return }
        confirm(key)
    }
    @objc private func clearAll() { confirm(nil) }

    private func confirm(_ key: CookieKey?) {
        guard !busy, let window else { return }
        let selected = inventory
        let action = key == nil ? "Clear all cookies" : "Remove cookie"
        let detail: String
        if let key {
            if key.reviewUsesReference {
                detail = "Remove the selected cookie from \(selected.scope.title)? Its reference is \(key.fingerprint). The site may ask you to sign in again."
            } else {
                detail = "Remove \(key.name) for \(key.domain) at path \(key.path) from \(selected.scope.title)? The site may ask you to sign in again."
            }
        } else {
            detail = "Clear every cookie in \(selected.scope.title)? Sites in this store may sign you out or forget your preferences."
        }
        busy = true
        render()
        Task { @MainActor in
            defer { busy = false; render() }
            guard await prompt.ask(in: window, title: action, detail: detail, accept: action),
                  inventory === selected, self.window === window, !isHiddenOrHasHiddenAncestor else { return }
            if let key { feedback = await selected.delete(key) } else { feedback = await selected.clear() }
            screen = .list
        }
    }
}
