// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporViewport
import WebKit

/// Each tab keeps its own WebKit store, page, and request. Only the selected
/// tab belongs to the visible window, including for file and passkey sheets.
/// spec[impl ui.surfaces.shared]
@MainActor
package final class BrowserWorkspace: NSObject, NSWindowDelegate {
    package enum Profile: Hashable {
        case personal, named(String), temporary

        package var name: String {
            switch self {
            case .personal: "Personal"
            case .named(let name): name
            case .temporary: "Temporary"
            }
        }

        // Named stores keep their identifiers even when they share a
        // built-in label. Disambiguate them before anyone signs in.
        package var displayName: String {
            guard case .named(let name) = self,
                  ["personal", "temporary"].contains(name.lowercased()) else { return self.name }
            return "Agent · \(name)"
        }
    }

    @MainActor
    package final class Tab {
        let profile: Profile
        let backing: NSWindow
        let body: NSView
        let desktop: DesktopBrowserWindowController?
        let handoff: HandoffSession?
        let page: WKWebView?
        var observers: [NSKeyValueObservation] = []
        package var didMove: ((NSWindow) -> Void)?
        package var close: (() -> Void)?
        package var mayLeave: () -> Bool = { true }
        package private(set) weak var workspace: BrowserWorkspace?

        init(desktop: DesktopBrowserWindowController) {
            self.desktop = desktop
            profile = .personal
            backing = desktop.window
            body = backing.contentView!
            handoff = nil
            page = nil
        }

        package init(profile: Profile, window: NSWindow, page: WKWebView, handoff: HandoffSession) {
            self.profile = profile
            self.handoff = handoff
            self.page = page
            desktop = nil
            backing = window
            body = window.contentView!
        }

        var address: URL? {
            if let desktop { return desktop.showingLibrary ? nil : desktop.mountedPage?.url }
            return page?.url
        }

        var favicon: HistoryIcon? {
            guard let address, let value = desktop?.favicon ?? handoff?.favicon else { return nil }
            if address == value.url { return value.icon }
            // History does not commit a second visit for a fragment or query
            // change. Keep the icon only within the same eligible location.
            guard let location = BrowserHistoryPrivacy.location(address),
                  location == BrowserHistoryPrivacy.location(value.url) else { return nil }
            return value.icon
        }

        var label: String {
            if let desktop { return desktop.workspaceTitle }
            if let title = page?.title, !title.isEmpty { return title }
            return page?.url?.host ?? "New tab"
        }

        fileprivate func join(_ owner: BrowserWorkspace?) {
            workspace = owner
            observers.removeAll()
            desktop?.workspaceChanged = nil
            handoff?.onDismissTab = nil
            handoff?.onStateChange = nil
            handoff?.footer.showsAddressAbovePage = owner != nil
            guard let owner else { return }
            let changed: @MainActor () -> Void = { [weak owner] in owner?.refresh() }
            desktop?.workspaceChanged = changed
            handoff?.onDismissTab = { [weak self, weak owner] in
                guard let self else { return }
                owner?.remove(self)
            }
            handoff?.onStateChange = changed
            if let page {
                observers = [
                    page.observe(\.isLoading, options: [.initial, .new]) { [weak self] _, _ in
                        Task { @MainActor in self?.readTransientIcon() }
                    },
                    page.observe(\.title) { _, _ in Task { @MainActor in changed() } },
                    page.observe(\.url) { _, _ in Task { @MainActor in changed() } },
                ]
            }
        }

        // Temporary and offscreen pages have no history writer. Only inline
        // icons are eligible in a nonpersistent WebKit store.
        private func readTransientIcon() {
            guard let page, !page.configuration.websiteDataStore.isPersistent,
                  !page.isLoading, let url = page.url, workspace != nil else { return }
            Task { [weak self, weak page] in
                guard let page, let icon = await HistorySiteIcon.read(from: page, expected: url),
                      let self, workspace != nil, page.url == url else { return }
                handoff?.favicon = (url, icon)
            }
        }

        package func remove() { workspace?.remove(self) }
    }

    package let window: HandoffWindow
    let chrome: WorkspaceChrome
    let badges: ProfileBadges
    private(set) var tabs: [Tab] = []
    private(set) var selected: Tab?
    private let offscreen: Bool
    package var configureDesktop: ((DesktopBrowserWindowController) -> Void)?
    package var newAgentTab: ((Profile) -> Void)?
    package var allowAgents: (() -> Void)? {
        didSet {
            for tab in tabs { tab.desktop?.home.welcome?.update() }
            refresh()
        }
    }
    package var profiles: [String] = [] { didSet { refresh() } }
    package var reloadProfiles: (() -> Void)?
    package var didHide: (() -> Void)?
    private var sidebarOverride: Bool?
    private var closing = false

    package init(offscreen: Bool = false, size: NSSize = NSSize(width: 1120, height: 760)) {
        self.offscreen = offscreen
        badges = ProfileBadges(file: offscreen ? nil : ProfileIndexStore.defaultFileURL()
            .deletingLastPathComponent().appendingPathComponent("profile-icons.json"),
            history: offscreen ? nil : .shared)
        window = HandoffWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.offscreen = offscreen
        chrome = WorkspaceChrome(frame: NSRect(origin: .zero, size: size))
        super.init()
        VaporWindowChrome.configure(window, title: "Vapor Browser", background: BrowserSurface.chrome,
                                    toolbarID: "VaporBrowserWorkspace")
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        window.contentView = chrome
        chrome.workspace = self
        badges.didLoadIcon = { [weak chrome] in chrome?.updateIcon(for: $0) }
        window.shortcut = { [weak self] in self?.shortcut($0) ?? false }
        if offscreen { window.setFrameOrigin(NSPoint(x: -12000, y: -12000)) }
        else { window.center() }
    }

    package var visible: Bool { window.isVisible || window.isMiniaturized }
    package var currentDesktop: DesktopBrowserWindowController? { selected?.desktop }

    @discardableResult
    package func newDesktop() -> DesktopBrowserWindowController? {
        guard canSwitch else { return nil }
        let desktop = DesktopBrowserWindowController(dataStore: offscreen ? .nonPersistent() : .default(), offscreen: offscreen)
        configureDesktop?(desktop)
        desktop.home.installWelcome(in: self)
        let tab = Tab(desktop: desktop)
        present(tab)
        return desktop
    }

    package func show() {
        if selected == nil { newDesktop() }
        if offscreen {
            window.orderBack(nil)
        } else {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    var canSwitch: Bool { window.attachedSheet == nil && (selected?.mayLeave() ?? true) }

    package var canSelectRequest: Bool {
        canSwitch && selected?.handoff?.isActive != true && selected?.desktop?.addressField.currentEditor() == nil
    }

    /// A request arriving behind another app or a review must not replace
    /// the document under the person's pointer.
    @discardableResult
    package func present(_ tab: Tab, select: Bool = true) -> Bool {
        // Explicit selection is all or nothing. A presenter may separately
        // enqueue a genuine handoff with select: false.
        if select, selected != nil, selected !== tab, !canSwitch { return false }
        if tabs.isEmpty { reloadProfiles?() }
        if !tabs.contains(where: { $0 === tab }) {
            tabs.append(tab)
            tab.join(self)
        }
        if selected !== tab, selected == nil || select {
            dismissOverlay()
            unmount()
            selected = tab
            tab.backing.contentView = nil
            chrome.stage.addSubview(tab.body)
            window.navigate = (tab.backing as? HandoffWindow)?.navigate
            refresh()
            chrome.layoutSubtreeIfNeeded()
            tab.desktop?.embed(in: window)
            tab.didMove?(window)
            if let handoff = tab.handoff, let page = tab.page {
                window.makeFirstResponder(handoff.initialResponder(for: page))
            }
        } else { refresh() }
        return selected === tab
    }

    private func unmount() {
        guard let old = selected else { return }
        window.makeFirstResponder(nil)
        window.navigate = nil
        selected = nil
        old.desktop?.embed(in: nil)
        old.body.removeFromSuperview()
        old.backing.contentView = old.body
        old.didMove?(old.backing)
    }

    func remove(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: index)
        if selected === tab { unmount() }
        tab.join(nil)
        tab.desktop?.hide()
        if selected == nil, !closing {
            if tabs.isEmpty { window.orderOut(nil); didHide?() }
            else { present(tabs[min(index, tabs.count - 1)]) }
        } else if !closing { refresh() }
    }

    func closeCurrent() {
        guard window.attachedSheet == nil, let tab = selected else { return }
        if let close = tab.close { close() }
        else { remove(tab) }
    }

    package func hide() {
        closing = true
        if let sheet = window.attachedSheet, sheet.contentView is ProfileIconPicker { window.endSheet(sheet) }
        for tab in tabs {
            tab.handoff?.cancelAndHide()
            remove(tab)
        }
        closing = false
        window.orderOut(nil)
        didHide?()
    }

    func toggleSidebar() {
        sidebarOverride = !chrome.showsSidebar
        chrome.needsLayout = true
    }

    func sidebarVisible(width: CGFloat) -> Bool {
        sidebarOverride ?? (width >= 800)
    }

    func choose(_ profile: Profile) {
        guard canSwitch else { return }
        dismissOverlay()
        let candidates = tabs.filter { $0.profile == profile }
        if let tab = candidates.first(where: { $0.handoff?.isActive == true }) ?? candidates.last {
            present(tab)
        } else { newTab(in: profile) }
    }

    func newTab(in profile: Profile) {
        guard canSwitch else { return }
        dismissOverlay()
        if profile == .personal { newDesktop()?.focusAddress(showRecent: false) }
        else { newAgentTab?(profile) }
    }

    func library(settings: Bool) {
        guard canSwitch else { return }
        dismissOverlay()
        let tab = tabs.first { $0.desktop?.showingLibrary == true }
        if let tab { present(tab) }
        guard let page = tab?.desktop ?? newDesktop() else { return }
        if settings { page.showSettings() } else { page.showHistory() }
    }

    private func dismissOverlay() {
        if chrome.bounds.width < 800 { sidebarOverride = nil; chrome.needsLayout = true }
    }

    func refresh() {
        guard !closing else { return }
        let agent = tabs.contains { $0.handoff != nil }
        let minimum = agent ? NSSize(width: 560, height: 388) : NSSize(width: 420, height: 280)
        if window.contentMinSize != minimum {
            window.contentMinSize = minimum
            let size = chrome.bounds.size
            if size.width < minimum.width || size.height < minimum.height {
                window.setContentSize(NSSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height)))
            }
        }
        var names = Set(profiles)
        for case let .named(name) in tabs.map(\.profile) { names.insert(name) }
        var rows: [Profile] = [.personal] + names.sorted().map(Profile.named)
        if tabs.contains(where: { $0.profile == .temporary }) { rows.append(.temporary) }
        window.title = selected.map { "\($0.label) · \($0.profile.displayName) · Vapor Browser" } ?? "Vapor Browser"
        badges.register(rows)
        chrome.update(rows: rows, tabs: tabs, selected: selected, access: allowAgents != nil)
    }

    // spec[impl ui.button.effect]
    func shortcut(_ event: NSEvent) -> Bool {
        guard window.attachedSheet == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 48, flags == .control || flags == [.control, .shift],
           let i = tabs.firstIndex(where: { $0 === selected }) {
            let index = (i + (flags.contains(.shift) ? -1 : 1) + tabs.count) % tabs.count
            present(tabs[index])
            return true
        }
        if flags.isEmpty, event.keyCode == 53, chrome.showsSidebar, chrome.bounds.width < 800 {
            dismissOverlay()
            return true
        }
        if flags == [.command, .option], key == "s" { toggleSidebar(); return true }
        if flags == .command {
            switch key {
            case "l" where selected?.handoff != nil: return selected?.handoff?.focusLink() == true
            case "t": newTab(in: selected?.profile ?? .personal)
            case "w": closeCurrent()
            case "y": library(settings: false)
            case ",": library(settings: true)
            default:
                if let key, let number = Int(key), (1...9).contains(number), number <= tabs.count {
                    present(tabs[number == 9 ? tabs.count - 1 : number - 1])
                } else { return selected?.desktop?.handleShortcut(event) ?? false }
            }
            return true
        }
        return selected?.desktop?.handleShortcut(event) ?? false
    }

    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    package func windowDidResize(_ notification: Notification) {
        chrome.needsLayout = true
        selected?.desktop?.windowDidResize(notification)
    }

    package func windowWillBeginSheet(_ notification: Notification) { selected?.handoff?.windowWillBeginSheet(notification) }
    package func windowDidEndSheet(_ notification: Notification) { selected?.handoff?.windowDidEndSheet(notification) }
    #if compiler(>=6.2) && VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
    package func windowDidResignKey(_ notification: Notification) { selected?.handoff?.windowDidResignKey(notification) }
    #endif
}
