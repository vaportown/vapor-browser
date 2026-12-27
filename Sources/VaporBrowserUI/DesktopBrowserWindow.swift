// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporViewport
import WebKit

/// Person-operated desktop browser. All navigation, including links opened by Launch Services,
/// goes through the same WebKit store and address policy.
@MainActor
public final class DesktopBrowserWindowController: NSObject, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate, NSWindowDelegate {
    private let backing: NSWindow
    private weak var host: NSWindow?
    var window: NSWindow { host ?? backing }
    private(set) var favicon: (url: URL, icon: HistoryIcon)?
    var workspaceChanged: (() -> Void)?
    var showingHistory: Bool { !home.isHidden }
    var showingSettings: Bool { settings?.isHidden == false }
    var showingLibrary: Bool { showingHistory || showingSettings }
    var workspaceTitle: String {
        if showingHistory { return home.welcome?.isHidden == false ? "New tab" : "History" }
        if showingSettings { return "Settings" }
        if let title = mountedPage?.title, !title.isEmpty { return title }
        return committedURL?.host ?? "New tab"
    }

    func embed(in window: NSWindow?) {
        host = window
        headerInset?.constant = 0
        if window == nil {
            dismissSuggestions()
            home.pause()
        } else if showingHistory { home.resume() }
    }

    let addressField = NSTextField()
    let statusLabel = NSTextField(labelWithString: "")
    let noticeRow = NSView()
    let noticeLabel = NSTextField(wrappingLabelWithString: "")
    let noticeDismiss = BrowserActionButton(title: "Dismiss", compact: true)
    /// Seconds the notice must stay in front of the person before it counts as seen.
    static let noticeSeenSeconds = 10
    private var noticeSeen: (@MainActor () -> Void)?
    private var noticeKeySeconds = 0
    private var noticeTimer: Timer?
    let toolbar: NSView = BrowserHeader()
    private var headerInset: NSLayoutConstraint?
    private var headerHeight: NSLayoutConstraint?
    private let dataStore: WKWebsiteDataStore
    private(set) var mountedPage: WKWebView?
    var filePicker = WebFilePicker()
    let home: BrowserHistoryView
    let suggestions = BrowserSuggestionView()
    let addressSurface = NSView()
    let content = NSView()

    public var liveHandoffs: (() async -> [HistoryHandoff])?
    public var onCheckPendingHandoffs: (() async -> Void)?
    public var onFocusHandoff: ((HistoryHandoff) async throws -> Void)?
    public var makeSettingsView: ((@escaping (String) -> Void) -> NSView)? { didSet { updateControls() } }
    public private(set) var desktopHistorySession: HistorySession
    private var sessionEnded = false
    private var acceptsPageActivity = true
    private weak var endedNavigation: WKNavigation?

    private let history: BrowserHistoryStore?
    private let persistentStore: Bool
    private let offscreen: Bool
    private let loadRequest: @MainActor (WKWebView, URLRequest) -> WKNavigation?
    private var settings: NSView?
    private var navigation: WKNavigation?
    private var committedURL: URL?
    private var observedNavigationCommit = false
    private var addressObservation: NSKeyValueObservation?
    private(set) var searchTask: Task<Void, Never>?
    private var visitTask: Task<Void, Never>?
    private var visit: (id: String, date: Date, url: URL)?
    private let backButton = DesktopBrowserWindowController.navigationButton(symbol: "chevron.left", label: "Go back")
    private let forwardButton = DesktopBrowserWindowController.navigationButton(symbol: "chevron.right", label: "Go forward")
    private let reloadButton = DesktopBrowserWindowController.navigationButton(symbol: "arrow.clockwise", label: "Reload page")
    private let homeButton = DesktopBrowserWindowController.navigationButton(symbol: "clock.arrow.circlepath", label: "Browsing history")
    private let settingsButton = DesktopBrowserWindowController.navigationButton(symbol: "gearshape", label: "Settings")
    private var showingPage = false
    private var restoring = false
    private enum Location {
        case history(BrowserHistoryView.Screen)
        case settings
        case page(URL, WKBackForwardListItem?)
    }
    private var trail: [Location] = [.history(.timeline)]
    private var current = 0

    public convenience init(dataStore: WKWebsiteDataStore, offscreen: Bool = false) {
        self.init(dataStore: dataStore, offscreen: offscreen, history: dataStore.isPersistent ? .shared : nil) { $0.load($1) }
    }

    init(dataStore: WKWebsiteDataStore, offscreen: Bool, history: BrowserHistoryStore? = nil,
         loadRequest: @escaping @MainActor (WKWebView, URLRequest) -> WKNavigation?) {
        self.offscreen = offscreen
        self.loadRequest = loadRequest
        self.history = history
        persistentStore = dataStore.isPersistent
        desktopHistorySession = Self.newHumanSession()
        home = BrowserHistoryView(history: history)
        let rect = NSRect(x: 0, y: 0, width: 1060, height: 720)
        let browserWindow = DesktopBrowserWindow(rect: rect, offscreen: offscreen)
        backing = browserWindow
        self.dataStore = dataStore
        super.init()
        if persistentStore { CookieObservations.shared.track(store: dataStore, profile: nil) }
        VaporWindowChrome.configure(window, title: "Vapor Browser", background: BrowserSurface.panel,
                                    toolbarID: "VaporBrowserToolbar")
        window.contentMinSize = NSSize(width: 420, height: 280)
        window.initialFirstResponder = addressField
        window.delegate = self
        browserWindow.handleShortcut = { [weak self] event in self?.handleShortcut(event) ?? false }
        if offscreen { window.setFrameOrigin(NSPoint(x: -12000, y: -12000)) }
        else { window.center() }
        addressField.delegate = self
        addressField.target = self
        addressField.action = #selector(submitAddress)
        for (button, action) in [(backButton, #selector(goBack)), (forwardButton, #selector(goForward)),
                                 (reloadButton, #selector(reload)), (settingsButton, #selector(showSettings)),
                                 (homeButton, #selector(showHistory))] {
            button.target = self
            button.action = action
        }
        suggestions.choose = { [weak self] in self?.navigate($0) }
        home.openURL = { [weak self] url in self?.open(url) }
        home.goHome = { [weak self] in self?.showHistory() }
        home.focusAddress = { [weak self] in self?.focusAddress() }
        home.showSession = { [weak self] id in self?.showSession(id) }
        home.liveHandoffs = { [weak self] in await self?.liveHandoffs?() ?? [] }
        home.checkPendingHandoffs = { [weak self] in await self?.onCheckPendingHandoffs?() }
        home.focusHandoff = { [weak self] handoff in self?.openHandoff(handoff) }
        installContent()
        updateControls()
    }

    /// History, search and settings are local views. Mount a single page on the
    /// first navigation, then retain it for Back, Forward and in-page state.
    var webView: WKWebView {
        if let mountedPage { return mountedPage }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.applicationNameForUserAgent = BrowserUserAgent.applicationName()
        let webView = WKWebView(frame: content.bounds, configuration: configuration)
        mountedPage = webView
        webView.isHidden = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        addressObservation = webView.observe(\.url) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.navigation == nil, !self.webView.isLoading else { return }
                self.updateSameDocumentAddress()
            }
        }
        mount(webView)
        return webView
    }

    public var isVisible: Bool { window.isVisible || window.isMiniaturized }

    public func show() {
        acceptsPageActivity = true
        // An external URL can open before show(). Read history only if the
        // window actually opens on it, and lay it out before the first frame.
        if !home.isHidden { home.resume() }
        if offscreen {
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
            window.orderBack(nil)
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        } else {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate()
        }
        if persistentStore, !sessionEnded, showingPage, !webView.isHidden, let committedURL {
            CookieObservations.shared.visit(profile: nil, tabID: desktopHistorySession.id, sessionID: desktopHistorySession.id, url: committedURL)
        }
    }

    public func hide() {
        endHumanSession()
        home.pause()
        dismissSuggestions()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderOut(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        home.pause()
        dismissSuggestions()
        endHumanSession()
    }

    private static func newHumanSession() -> HistorySession {
        let id = UUID().uuidString
        return HistorySession(id: id, profile: HistorySession.desktopProfile, source: .human, tabID: id)
    }

    private func endHumanSession() {
        filePicker.cancel()
        leaveCookies()
        visit = nil
        endedNavigation = navigation
        sessionEnded = true
        acceptsPageActivity = false
    }

    public static func accepts(_ url: URL) -> Bool { BrowserOmnibar.accepts(url) }

    @discardableResult
    public func open(_ url: URL) -> Bool {
        guard Self.accepts(url) else { return false }
        acceptsPageActivity = true
        restoring = false
        preparePage(url)
        navigation = loadRequest(webView, URLRequest(url: url))
        guard navigation != nil else {
            showLoadError(nil, error: URLError(.cannotLoadFromNetwork))
            return false
        }
        return true
    }

    private func preparePage(_ url: URL) {
        filePicker.cancel()
        dismissSuggestions()
        home.pause()
        if addressField.currentEditor() != nil { window.makeFirstResponder(nil) }
        home.isHidden = true
        settings?.isHidden = true
        showingPage = true
        addressField.stringValue = url.absoluteString
        // Never label the previous interactive document with the new destination.
        webView.isHidden = true
        setStatus("")
        updateControls()
    }

    @objc func submitAddress() {
        let destination = suggestions.active ?? BrowserOmnibar.destination(for: addressField.stringValue, preferHistory: !showingPage)
        navigate(destination)
    }

    private func navigate(_ destination: BrowserOmnibar.Destination) {
        dismissSuggestions()
        switch destination {
        case .page(let url): open(url)
        case .history(let query): present(.history(.results(query)))
        case .web(let query):
            if let url = BrowserOmnibar.webSearch(query) { open(url) }
        case .invalid:
            setStatus("Enter a valid HTTP or HTTPS address.")
            focusAddress(showRecent: false)
        }
    }

    private func openHandoff(_ handoff: HistoryHandoff) {
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let onFocusHandoff else { throw CocoaError(.fileNoSuchFile) }
                try await onFocusHandoff(handoff)
            } catch {
                setStatus("This request is no longer available. Check Needs you for the latest requests.")
                home.refresh()
            }
        }
    }

    @objc public func showHistory() { present(.history(.timeline)) }
    func showSession(_ id: String) { present(.history(.session(id))) }
    @objc public func showSettings() {
        guard persistentStore || makeSettingsView != nil else { return }
        present(.settings)
    }

    private func present(_ location: Location, remember: Bool = true) {
        filePicker.cancel()
        dismissSuggestions()
        if navigation != nil { webView.stopLoading(); navigation = nil }
        if addressField.currentEditor() != nil { window.makeFirstResponder(nil) }
        setStatus("")
        showingPage = false
        restoring = false
        mountedPage?.isHidden = true
        home.pause()
        addressField.stringValue = ""
        if remember { append(location) }
        switch location {
        case .history(let screen):
            settings?.isHidden = true
            home.isHidden = false
            home.display(screen, at: current, returning: !remember)
            if case .results(let query) = screen { addressField.stringValue = query }
        case .settings:
            home.isHidden = true
            if settings == nil {
                let onOpenSession: (String) -> Void = { [weak self] id in self?.showSession(id) }
                if let makeSettingsView { settings = makeSettingsView(onOpenSession) }
                else if persistentStore {
                    settings = CookieSettingsView(onOpenWebsite: { [weak self] url in _ = self?.open(url) },
                                                  onOpenSession: onOpenSession)
                }
                if let settings { mount(settings) }
            }
            settings?.isHidden = false
        case .page: return
        }
        updateControls()
    }

    @objc func goBack() { traverse(-1) }
    @objc func goForward() { traverse(1) }

    private func traverse(_ delta: Int) {
        let index = current + delta
        guard trail.indices.contains(index) else { return }
        current = index
        switch trail[index] {
        case .page(let url, let item):
            preparePage(url)
            if webView.url == url, committedURL == url, item == nil || item === webView.backForwardList.currentItem {
                committedURL = url
                webView.isHidden = false
                if sessionEnded { recordCommit(url); enrichVisit() }
                updateAddress()
            } else {
                restoring = true
                if let item, let request = webView.go(to: item) { navigation = request }
                else { navigation = loadRequest(webView, URLRequest(url: url)) }
            }
        case let surface: present(surface, remember: false)
        }
        updateControls()
    }

    private func append(_ location: Location) {
        switch (trail[current], location) {
        case (.history(let a), .history(let b)) where a == b: return
        case (.settings, .settings): return
        case (.page(let a, let x), .page(let b, let y)) where a == b && x === y: return
        default: break
        }
        if current + 1 < trail.count {
            home.discardForwardPositions(after: current)
            trail.removeSubrange((current + 1)..<trail.count)
        }
        trail.append(location)
        current = trail.count - 1
    }

    @objc private func reload() {
        if !home.isHidden { home.refresh(); return }
        guard showingPage else { return }
        if webView.isLoading { webView.stopLoading() }
        else if let committedURL { restoring = true; navigation = webView.reload() ?? loadRequest(webView, URLRequest(url: committedURL)) }
    }

    func focusAddress(showRecent: Bool = true) {
        window.makeFirstResponder(addressField)
        addressField.currentEditor()?.selectAll(nil)
        if showRecent { updateSuggestions(input: addressField.stringValue) }
    }

    public func controlTextDidChange(_ notification: Notification) {
        setStatus("")
        updateSuggestions(input: addressField.stringValue)
    }

    public func controlTextDidBeginEditing(_ notification: Notification) {
        addressSurface.layer?.borderColor = BrowserSurface.tint.cgColor
    }

    public func controlTextDidEndEditing(_ notification: Notification) {
        addressSurface.layer?.borderColor = BrowserSurface.rule.cgColor
        dismissSuggestions()
        Task { @MainActor [weak self] in
            guard let self, navigation == nil, showingPage, !webView.isHidden else { return }
            updateAddress()
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !suggestions.isHidden else { return false }
            suggestions.move(commandSelector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
        case #selector(NSResponder.insertTab(_:)):
            guard case .page(let url) = suggestions.active, url.absoluteString != addressField.stringValue else { return false }
            addressField.stringValue = url.absoluteString
            textView.string = url.absoluteString
            textView.setSelectedRange(NSRange(location: (url.absoluteString as NSString).length, length: 0))
            updateSuggestions(input: url.absoluteString)
        case #selector(NSResponder.insertNewline(_:)):
            submitAddress()
        case #selector(NSResponder.cancelOperation(_:)):
            dismissSuggestions()
            window.makeFirstResponder(showingPage ? webView : nil)
            if showingPage { updateAddress() }
            else if case .results(let query) = home.screen { addressField.stringValue = query }
            else { addressField.stringValue = "" }
        default: return false
        }
        return true
    }

    func updateSuggestions(input: String) {
        searchTask?.cancel()
        sizeSuggestions()
        let preferHistory = !showingPage
        suggestions.update(BrowserOmnibar.options(text: input, preferHistory: preferHistory, visits: []))
        guard let history, !suggestions.options.isEmpty || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        searchTask = Task { [weak self] in
            do {
                let visits: [HistoryVisit]
                if input.isEmpty {
                    visits = try await history.timeline(limit: BrowserOmnibar.suggestionLimit).compactMap(\.lastVisit)
                } else {
                    // Start local text matching on this keystroke. Only the sentence model
                    // waits for a pause in typing. Keep the chosen destination as rows arrive.
                    let settled = ContinuousClock.now + .milliseconds(100)
                    let first = try await history.textSuggestions(query: input, limit: 8)
                    try Task.checkCancellation()
                    if !first.visits.isEmpty {
                        self?.suggestions.update(BrowserOmnibar.options(text: input, preferHistory: preferHistory, visits: first.visits),
                                                 preservingSelection: true)
                        if let icons = try? await history.localIcons(for: first.visits), !Task.isCancelled {
                            self?.suggestions.showIcons(icons)
                        }
                    }
                    guard first.canExpand, let count = self?.suggestions.options.count,
                          count < BrowserOmnibar.suggestionLimit else { return }
                    try await Task.sleep(until: settled, clock: .continuous)
                    visits = try await history.search(query: input, profile: nil, limit: 8)
                }
                guard !Task.isCancelled else { return }
                self?.suggestions.update(BrowserOmnibar.options(text: input, preferHistory: preferHistory, visits: visits), preservingSelection: true)
                if let icons = try? await history.localIcons(for: visits), !Task.isCancelled {
                    self?.suggestions.showIcons(icons)
                }
            } catch { /* The typed address and search actions remain available. */ }
        }
    }

    private func dismissSuggestions() {
        searchTask?.cancel()
        suggestions.update([])
    }

    public func windowDidResize(_ notification: Notification) {
        window.contentView?.layoutSubtreeIfNeeded()
        sizeSuggestions()
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        headerInset?.constant = 0
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        let metrics = VaporWindowChrome.metrics(in: window)
        headerInset?.constant = metrics.buttonsInset - 6
        headerHeight?.constant = metrics.height
    }

    private func sizeSuggestions() {
        suggestions.fit(below: addressSurface)
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if flags.isEmpty, !home.isHidden, suggestions.isHidden, addressField.currentEditor() == nil,
           !(window.firstResponder is NSButton && [36, 49, 76].contains(event.keyCode)),
           home.navigate(keyCode: event.keyCode) { return true }
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "l", "k": focusAddress()
            case "y": showHistory()
            case ",": showSettings()
            case "[": goBack()
            case "]": goForward()
            case "r": reload()
            default: return false
            }
            return true
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "h" {
            showHistory()
            return true
        }
        return false
    }

    private func installContent() {
        let root = NSView()
        window.appearance = NSAppearance(named: .darkAqua)
        BrowserSurface.layer(root, color: BrowserSurface.panel)
        window.contentView = root
        let metrics = VaporWindowChrome.metrics(in: window)
        BrowserSurface.layer(toolbar, color: BrowserSurface.panel)
        BrowserSurface.layer(addressSurface, color: BrowserSurface.field, radius: 6)
        addressSurface.layer?.borderColor = BrowserSurface.rule.cgColor
        addressSurface.layer?.borderWidth = 1
        addressField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        addressField.textColor = BrowserSurface.ink
        addressField.cell?.sendsActionOnEndEditing = false
        addressField.isBordered = false
        addressField.isBezeled = false
        addressField.drawsBackground = false
        addressField.usesSingleLineMode = true
        addressField.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        addressField.setContentHuggingPriority(.init(1), for: .horizontal)
        addressField.lineBreakMode = .byTruncatingTail
        addressField.focusRingType = .none
        statusLabel.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = BrowserSurface.tint
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.maximumNumberOfLines = 2
        statusLabel.isHidden = true
        let row = BrowserHeader()
        let height = row.heightAnchor.constraint(equalToConstant: metrics.height)
        headerHeight = height
        let buttons = [backButton, forwardButton, reloadButton, homeButton, settingsButton]
        for button in buttons {
            row.addSubview(button)
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        addressSurface.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(addressSurface)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            height,
            backButton.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor),
            reloadButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor),
            addressSurface.leadingAnchor.constraint(equalTo: reloadButton.trailingAnchor, constant: 4),
            addressSurface.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            homeButton.leadingAnchor.constraint(equalTo: addressSurface.trailingAnchor, constant: 4),
            settingsButton.leadingAnchor.constraint(equalTo: homeButton.trailingAnchor),
            settingsButton.trailingAnchor.constraint(equalTo: row.trailingAnchor),
        ])
        noticeLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        noticeLabel.textColor = BrowserSurface.ink
        // At the smallest width the opt-out command wraps to a fourth line.
        noticeLabel.maximumNumberOfLines = 0
        noticeDismiss.target = self
        noticeDismiss.action = #selector(dismissNotice)
        noticeDismiss.setAccessibilityLabel("Dismiss notice")
        BrowserSurface.layer(noticeRow, color: BrowserSurface.raised, radius: 7)
        for view in [noticeLabel, noticeDismiss] {
            view.translatesAutoresizingMaskIntoConstraints = false
            noticeRow.addSubview(view)
        }
        noticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            noticeLabel.leadingAnchor.constraint(equalTo: noticeRow.leadingAnchor, constant: 10),
            noticeLabel.topAnchor.constraint(equalTo: noticeRow.topAnchor, constant: 7),
            noticeLabel.bottomAnchor.constraint(equalTo: noticeRow.bottomAnchor, constant: -7),
            noticeDismiss.leadingAnchor.constraint(equalTo: noticeLabel.trailingAnchor, constant: 10),
            noticeDismiss.trailingAnchor.constraint(equalTo: noticeRow.trailingAnchor, constant: -6),
            noticeDismiss.centerYAnchor.constraint(equalTo: noticeRow.centerYAnchor),
        ])
        noticeRow.isHidden = true
        let controls = NSStackView(views: [row, statusLabel, noticeRow])
        controls.orientation = .vertical
        controls.alignment = .trailing
        controls.spacing = 4
        let inset = row.leadingAnchor.constraint(equalTo: controls.leadingAnchor, constant: metrics.buttonsInset - 6)
        headerInset = inset
        let divider = NSView()
        BrowserSurface.layer(divider, color: BrowserSurface.rule)
        for view in [toolbar, content, addressSurface, addressField, controls, suggestions, noticeRow, divider] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        BrowserSurface.layer(content, color: BrowserSurface.panel)
        addressSurface.addSubview(addressField)
        toolbar.addSubview(controls)
        toolbar.addSubview(divider)
        root.addSubview(content)
        root.addSubview(toolbar)
        mount(home)
        root.addSubview(suggestions)
        // Keep the menu beside the field edges when there is room. At the minimum
        // window width, use the space below the toolbar buttons for longer addresses.
        let width = suggestions.widthAnchor.constraint(equalTo: addressSurface.widthAnchor)
        width.priority = .defaultLow
        let centered = suggestions.centerXAnchor.constraint(equalTo: addressSurface.centerXAnchor)
        centered.priority = .init(240)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor), toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            controls.topAnchor.constraint(equalTo: toolbar.topAnchor),
            controls.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
            controls.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 6),
            controls.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -6),
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor), divider.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
            inset, row.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            statusLabel.widthAnchor.constraint(equalTo: controls.widthAnchor),
            noticeRow.widthAnchor.constraint(equalTo: controls.widthAnchor),
            addressSurface.heightAnchor.constraint(equalToConstant: 27),
            addressField.leadingAnchor.constraint(equalTo: addressSurface.leadingAnchor, constant: 9),
            addressField.trailingAnchor.constraint(equalTo: addressSurface.trailingAnchor, constant: -9),
            addressField.centerYAnchor.constraint(equalTo: addressSurface.centerYAnchor),
            width, centered, suggestions.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            suggestions.widthAnchor.constraint(greaterThanOrEqualTo: addressSurface.widthAnchor),
            suggestions.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 8),
            suggestions.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -8),
            suggestions.topAnchor.constraint(equalTo: addressSurface.bottomAnchor, constant: 5),
            content.topAnchor.constraint(equalTo: toolbar.bottomAnchor), content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor), content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
    }

    private func mount(_ view: NSView) {
        BrowserSurface.layer(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: content.topAnchor), view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor), view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
    }

    // spec[impl ui.button.effect]
    private static func navigationButton(symbol: String, label: String) -> BrowserActionButton {
        BrowserActionButton(title: label, symbol: symbol)
    }

    /// Leave an unanswered notice and its callback in place.
    package func showUpdateNotice(_ text: String) -> Bool {
        guard noticeRow.isHidden else { return false }
        showNotice(text, onSeen: {})
        return true
    }

    /// Shows a one-time message, such as the usage reporting notice, under the address field until
    /// the person dismisses it. Page status never replaces it. `onSeen` runs once: when the person
    /// chooses Dismiss, or after the window has been key and on screen for `noticeSeenSeconds`.
    /// An offscreen window never counts.
    public func showNotice(_ text: String, onSeen: @escaping @MainActor () -> Void) {
        noticeLabel.stringValue = text
        noticeRow.isHidden = false
        noticeSeen = onSeen
        noticeKeySeconds = 0
        noticeTimer?.invalidate()
        noticeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickNotice() }
        }
    }

    func tickNotice() {
        guard !offscreen, !noticeRow.isHidden, noticeRow.window === window, suggestions.isHidden, window.isVisible,
              window.isKeyWindow, !window.isMiniaturized else { return }
        noticeKeySeconds += 1
        if noticeKeySeconds >= Self.noticeSeenSeconds { noticeWasSeen() }
    }

    @objc func dismissNotice() {
        noticeRow.isHidden = true
        noticeWasSeen()
    }

    private func noticeWasSeen() {
        noticeTimer?.invalidate()
        noticeTimer = nil
        let seen = noticeSeen
        noticeSeen = nil
        seen?()
    }

    private func setStatus(_ status: String) {
        statusLabel.stringValue = status
        statusLabel.isHidden = status.isEmpty
    }

    private func updateAddress() {
        guard showingPage, addressField.currentEditor() == nil, let committedURL else { return }
        addressField.stringValue = committedURL.absoluteString
    }

    private func updateSameDocumentAddress() {
        guard showingPage, !webView.isHidden, let url = webView.url, Self.accepts(url), let committedURL, url != committedURL,
              let old = URLComponents(url: committedURL, resolvingAgainstBaseURL: false),
              let new = URLComponents(url: url, resolvingAgainstBaseURL: false),
              new.scheme == old.scheme, new.host == old.host, new.port == old.port else { return }
        self.committedURL = url
        recordCommit(url)
        enrichVisit()
        if showingPage { rememberPage(url); updateAddress() }
    }

    private func rememberPage(_ url: URL) {
        let item = webView.backForwardList.currentItem
        let location = Location.page(url, item)
        if restoring { trail[current] = location; restoring = false }
        else if let item, let existing = trail.lastIndex(where: {
            if case .page(let previousURL, let existing) = $0 { return existing === item && previousURL == url }
            return false
        }) { current = existing }
        else { append(location) }
        updateControls()
    }

    private func updateControls() {
        workspaceChanged?()
        let hint = showingPage ? "Web or address" : "History or address"
        if addressField.placeholderAttributedString?.string != hint {
            let label = showingPage ? "Search DuckDuckGo or enter an address" : "Search history or enter an address"
            addressField.placeholderAttributedString = NSAttributedString(string: hint,
                attributes: [.foregroundColor: BrowserSurface.muted, .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)])
            addressField.setAccessibilityLabel(label)
            addressField.toolTip = label + " (⌘L)"
        }
        backButton.isEnabled = current > 0
        forwardButton.isEnabled = current + 1 < trail.count
        reloadButton.isEnabled = showingPage || !home.isHidden
        let reloadLabel = showingPage ? "Reload page" : "Refresh history"
        reloadButton.setLabel(reloadLabel)
        reloadButton.toolTip = reloadLabel + " (⌘R)"
        settingsButton.isEnabled = persistentStore || makeSettingsView != nil
    }

    private func leaveCookies() {
        if persistentStore { CookieObservations.shared.leave(profile: nil, tabID: desktopHistorySession.id) }
    }

    private func recordCommit(_ url: URL) {
        guard acceptsPageActivity else { return }
        if sessionEnded {
            desktopHistorySession = Self.newHumanSession()
            sessionEnded = false
        }
        if persistentStore {
            CookieObservations.shared.visit(profile: nil, tabID: desktopHistorySession.id, sessionID: desktopHistorySession.id, url: url)
        }
        guard let history else { return }
        let stamp = (id: UUID().uuidString, date: Date(), url: url)
        visit = stamp
        let session = desktopHistorySession
        visitTask = Task {
            do {
                try await history.recordVisit(session: session, id: stamp.id, url: url, title: "", at: stamp.date)
            } catch { setStatus("This page could not be saved to browsing history.") }
        }
    }

    private func enrichVisit() {
        guard let history, let visit, webView.url == visit.url else { return }
        let session = desktopHistorySession, commit = visitTask
        Task { [weak self, weak webView] in
            guard let webView else { return }
            guard let document = await HistoryPageMetadata.read(from: webView, expectedURL: visit.url) else { return }
            await commit?.value
            do { try await history.recordVisit(session: session, id: visit.id, url: visit.url, title: document.title, metadata: document.fields, at: visit.date) }
            catch { self?.setStatus("This page could not be saved to browsing history."); return }
            let icon: HistoryIcon?
            if self?.persistentStore == true {
                icon = await HistorySiteIcon.capture(in: webView, history: history, session: session, visitID: visit.id, url: visit.url) {
                    self?.visit?.id == visit.id && self?.showingPage == true && self?.acceptsPageActivity == true
                }
            } else {
                icon = await HistorySiteIcon.read(from: webView, expected: visit.url)
            }
            guard let self, self.visit?.id == visit.id, webView.url == visit.url, acceptsPageActivity else { return }
            favicon = icon.map { (visit.url, $0) }
            workspaceChanged?()
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
        guard let url = action.request.url, Self.accepts(url) else {
            decisionHandler(.cancel)
            setStatus("This window opens HTTP and HTTPS addresses.")
            return
        }
        decisionHandler(.allow)
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated, let url = action.request.url { open(url) }
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        filePicker.choose(for: webView, parameters: parameters, frame: frame, completion: completionHandler)
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        filePicker.cancel()
        self.navigation = navigation
        observedNavigationCommit = false
        leaveCookies()
        setStatus("")
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard self.navigation === navigation, let url = webView.url, Self.accepts(url) else { return }
        commit(url, navigation: navigation)
    }

    private func commit(_ url: URL, navigation: WKNavigation?) {
        filePicker.cancel()
        observedNavigationCommit = true
        committedURL = url
        if endedNavigation !== navigation { recordCommit(url) }
        guard showingPage else { return }
        if addressField.currentEditor() != nil { window.makeFirstResponder(nil) }
        rememberPage(url)
        updateAddress()
        webView.isHidden = false
        if window.firstResponder === window { window.makeFirstResponder(webView) }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard self.navigation === navigation else { return }
        if let url = webView.url, Self.accepts(url), !observedNavigationCommit || url != committedURL {
            commit(url, navigation: navigation)
        }
        self.navigation = nil
        enrichVisit()
        updateControls()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showLoadError(navigation, error: error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showLoadError(navigation, error: error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        filePicker.cancel()
        navigation = nil
        leaveCookies()
        guard showingPage else { return }
        setStatus("The page closed unexpectedly. Press Return in the address field to reopen it.")
        focusAddress(showRecent: false)
    }

    private func showLoadError(_ failedNavigation: WKNavigation?, error: Error) {
        guard navigation === failedNavigation else { return }
        navigation = nil
        let recover = showingPage && webView.isHidden && !restoring
        restoring = false
        guard showingPage else { return }
        if recover {
            switch trail[current] {
            case .history, .settings:
                let attempted = addressField.stringValue
                present(trail[current], remember: false)
                addressField.stringValue = attempted
            case .page(let url, _):
                // Only reveal a previous page under its own committed address.
                if url == committedURL, webView.url == url {
                    addressField.stringValue = url.absoluteString
                    webView.isHidden = false
                }
            }
        }
        let failure = error as NSError
        if failure.domain != NSURLErrorDomain || failure.code != NSURLErrorCancelled || statusLabel.isHidden {
            setStatus("Couldn’t open the page. Check the address.")
        }
        focusAddress(showRecent: false)
        updateControls()
    }
}

@MainActor
private final class BrowserHeader: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

final class DesktopBrowserWindow: NSWindow {
    let offscreen: Bool
    var handleShortcut: ((NSEvent) -> Bool)?

    init(rect: NSRect, offscreen: Bool) {
        self.offscreen = offscreen
        super.init(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
    }
    override var canBecomeKey: Bool { !offscreen && super.canBecomeKey }
    override var canBecomeMain: Bool { !offscreen && super.canBecomeMain }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        offscreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleShortcut?(event) == true || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if handleShortcut?(event) != true { super.keyDown(with: event) }
    }
}
