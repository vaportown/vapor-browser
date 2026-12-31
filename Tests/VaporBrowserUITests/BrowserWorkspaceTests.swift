// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit
import XCTest
@testable import VaporBrowserUI

@MainActor
final class BrowserWorkspaceTests: StatelessPageTestCase {
    private func request(_ name: String) -> BrowserWorkspace.Tab {
        let window = HandoffWindow(contentRect: NSRect(x: -12000, y: -12000, width: 880, height: 680),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.offscreen = true
        window.isReleasedWhenClosed = false
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: .zero, configuration: configuration)
        let footer = installHandoffContentView(in: window, webView: page, profile: BrowserWorkspace.Profile.named(name).displayName,
                                                initialMessage: "Check this page.", initialURL: URL(string: "https://example.com"))
        let session = HandoffSession(window: window, footer: footer) {
            HandoffResult(status: $0, tabId: name, url: "https://example.com", title: name)
        }
        session.connectNavigation(to: page, onActivity: {})
        return BrowserWorkspace.Tab(profile: .named(name), window: window, page: page, handoff: session)
    }

    // spec[verify ui.surfaces.shared] spec[verify ui.button.effect]
    func testOneWindowKeepsRequestsAndPageStateSeparate() throws {
        NativeTestApplication.start()
        let workspace = BrowserWorkspace(offscreen: true)
        let first = request("Personal"), second = request("Temporary")
        let window = workspace.window
        workspace.present(first)
        workspace.show()
        defer { workspace.hide() }
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.title.contains("Agent · Personal"))
        XCTAssertFalse(workspace.canSelectRequest)
        XCTAssertEqual(first.profile.name, "Personal")
        XCTAssertEqual(BrowserWorkspace.Profile.personal.displayName, "Personal")
        XCTAssertEqual(BrowserWorkspace.Profile.temporary.displayName, "Temporary")
        XCTAssertEqual(BrowserWorkspace.Profile.named("temporary").displayName, "Agent · temporary")
        XCTAssertFalse(workspace.chrome.origin.stringValue.contains("Agent · Personal"))
        XCTAssertTrue(workspace.chrome.rows[1].accessibilityLabel()?.contains("Agent · Personal") == true)
        XCTAssertTrue(workspace.chrome.buttons[0].accessibilityLabel()?.contains("Agent · Personal") == true)
        first.mayLeave = { false }
        XCTAssertFalse(workspace.present(second))
        XCTAssertNil(second.workspace)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertFalse(workspace.present(second, select: false))
        XCTAssertTrue(second.workspace === workspace)
        XCTAssertTrue(first.page?.window === window)
        XCTAssertFalse(second.page?.window?.isVisible == true)
        XCTAssertEqual(workspace.chrome.buttons.count, 2)
        XCTAssertTrue(workspace.chrome.buttons[1].toolTip?.contains("Needs you") == true)
        try second.handoff?.beginBrowsing()
        XCTAssertFalse(workspace.chrome.buttons[1].toolTip?.contains("Needs you") == true)
        second.handoff?.begin()
        XCTAssertTrue(workspace.chrome.buttons[1].toolTip?.contains("Needs you") == true)
        let originalButton = workspace.chrome.buttons[0]
        workspace.refresh()
        XCTAssertTrue(workspace.chrome.buttons[0] === originalButton)
        XCTAssertFalse(workspace.present(second))
        first.mayLeave = { true }
        workspace.chrome.buttons[1].activate()
        XCTAssertTrue(second.page?.window === window)
        XCTAssertTrue(first.page?.window === first.backing)
        XCTAssertFalse(first.backing.isVisible)
        XCTAssertTrue(first.handoff?.isActive == true)
        window.setContentSize(NSSize(width: 560, height: 388))
        workspace.chrome.layoutSubtreeIfNeeded()
        XCTAssertFalse(workspace.chrome.showsSidebar)
        XCTAssertEqual(workspace.chrome.stage.bounds.width, 560)
        workspace.toggleSidebar()
        workspace.chrome.layoutSubtreeIfNeeded()
        XCTAssertTrue(workspace.chrome.showsSidebar)
        XCTAssertTrue(window.title.contains("Agent · Temporary"))
        XCTAssertEqual(second.profile.name, "Temporary")
        XCTAssertFalse(workspace.chrome.origin.stringValue.contains("Agent · Temporary"))
        XCTAssertTrue(workspace.chrome.rows[2].accessibilityLabel()?.contains("Agent · Temporary") == true)
        XCTAssertTrue(workspace.chrome.buttons[1].toolTip?.contains("Agent · Temporary") == true)
        workspace.choose(.named("Personal"))
        workspace.chrome.layoutSubtreeIfNeeded()
        XCTAssertFalse(workspace.chrome.showsSidebar)
        XCTAssertTrue(first.page?.window === window)
        XCTAssertTrue(first.handoff?.focusLink() == true)
        XCTAssertTrue(first.page?.window === window)
        second.handoff?.cancelAndHide()
        XCTAssertEqual(second.handoff?.result?.status, "cancelled")
        XCTAssertTrue(first.handoff?.isActive == true)
        XCTAssertTrue(window.isVisible)
        first.handoff?.returnToAgent()
        XCTAssertEqual(first.handoff?.result?.status, "done")
        XCTAssertTrue(first.page?.window === window)
        first.handoff?.cancelAndHide()
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(first.handoff?.result?.status, "done")
        XCTAssertTrue(workspace.tabs.isEmpty)
    }

    func testSystemProfilesRequireAReadableLoginListAndUseTheSharedSlotName() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".config/vapor/pool.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let profiles = SystemProfiles(home: home)
        let regular: Set<String> = ["work", "qa:one", "default", "claude-tools"]
        let saved = regular.union(["claude:team", "claude:team-2", "AGY:shared", "antigravity:old", "codex:old"])
        let all = saved.sorted()
        XCTAssertEqual(profiles.visible(saved, open: []), all)
        for invalid in ["{", "{}", #"{"accounts":[{"id":"claude:team"},{}]}"#] {
            try Data(invalid.utf8).write(to: file)
            XCTAssertEqual(profiles.visible(saved, open: []), all)
        }
        let fixture = Data(#"""
            {"accounts":[
                {"id":"claude:team-2","label":"claude:team"},
                {"id":"antigravity:old","facets":{"vapor-exclusive-slot":{"browser_profile":" AGY:shared "}}},
                {"id":"codex:unused"}
            ]}
            """#.utf8)
        try fixture.write(to: file)
        let current = regular.union(["AGY:shared", "claude:team-2"])
        XCTAssertEqual(profiles.visible(saved, open: []), current.sorted())
        XCTAssertEqual(profiles.visible(saved, open: ["claude:team", "ephemeral:tab_1"]),
                       current.union(["claude:team"]).sorted())
        XCTAssertEqual(try Data(contentsOf: file), fixture)
        let copy = home.appendingPathComponent("other.json")
        try FileManager.default.moveItem(at: file, to: copy)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: copy)
        XCTAssertEqual(profiles.visible(saved, open: []), all)
    }

    // spec[verify ui.design.shared-language]
    func testSystemProfilesStartFoldedAndPendingTabKeepsItsIdentity() async throws {
        NativeTestApplication.start()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".config/vapor/pool.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        func save(_ names: [String]) throws {
            let data = try JSONEncoder().encode(["accounts": names.map { ["id": $0] }])
            try data.write(to: file, options: .atomic)
        }
        let saved: Set<String> = ["claude:one", "agy:two", "codex:three", "claude-tools", "qa:one", "work", "claude:old"]
        let logins = ["claude:one", "agy:two", "codex:three", "codex:unused"]
        try save(logins)
        let system = SystemProfiles(home: home)
        let workspace = BrowserWorkspace(offscreen: true)
        defer { workspace.hide() }
        workspace.reloadProfiles = { [weak workspace] in
            workspace?.profiles = system.visible(saved, open: [])
        }
        let changes = try XCTUnwrap(system.observe {
            if workspace.visible { workspace.reloadProfiles?() }
        })
        defer { changes.cancel() }
        func waitForProfile(_ name: String, present: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while workspace.profiles.contains(name) != present, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(workspace.profiles.contains(name), present)
        }
        workspace.show()
        let chrome = workspace.chrome
        XCTAssertEqual(chrome.rows.count, 4)
        XCTAssertEqual(ProfileBadges.marks.count, 3)
        let disclosure = try XCTUnwrap(chrome.systemRow)
        disclosure.activate()
        XCTAssertEqual(chrome.rows.count, 7)
        XCTAssertEqual(chrome.iconButtons.count, 4)
        XCTAssertFalse(chrome.rows.contains { $0.toolTip == "claude:old" || $0.toolTip == "codex:unused" })
        try capture(workspace, "browser-system-profiles.png")
        let personal = workspace.selected
        try save(logins.filter { $0 != "claude:one" })
        try await waitForProfile("claude:one", present: false)
        XCTAssertEqual(chrome.rows.count, 6)
        XCTAssertFalse(chrome.rows.contains { $0.toolTip == "claude:one" })
        try capture(workspace, "browser-login-removed.png")
        try save(logins)
        try await waitForProfile("claude:one", present: true)
        XCTAssertEqual(chrome.rows.filter { $0.toolTip == "claude:one" }.count, 1)
        XCTAssertTrue(workspace.selected === personal)
        chrome.systemRow?.activate()
        XCTAssertEqual(chrome.rows.count, 4)
        XCTAssertTrue(chrome.rows.contains { $0.toolTip == "qa:one" })
        let pending = request("agy:two")
        workspace.present(pending, select: false)
        try save(logins.filter { $0 != "agy:two" })
        try await waitForProfile("agy:two", present: false)
        XCTAssertTrue(chrome.buttons.last?.toolTip?.contains("Needs you") == true)
        XCTAssertTrue(chrome.systemRow?.accessibilityLabel()?.contains("Needs you") == true)
        workspace.present(pending)
        XCTAssertTrue(chrome.rows.contains { $0.selected && $0.toolTip == "agy:two" })
        XCTAssertFalse(chrome.origin.isEditable)
        XCTAssertFalse(chrome.origin.stringValue.contains("agy:two"))
        pending.handoff?.returnToAgent()
        XCTAssertFalse(chrome.buttons.last?.toolTip?.contains("Needs you") == true)
        pending.handoff?.cancelAndHide()
        XCTAssertFalse(chrome.rows.contains { $0.toolTip == "agy:two" })
    }

    func testMatchingProfileFaviconReplacesOnlyItsIconWithoutOpeningATab() async throws {
        NativeTestApplication.start()
        let workspace = BrowserWorkspace(offscreen: true)
        workspace.profiles = ["example.com", "work"]
        workspace.show()
        defer { workspace.hide() }
        let chrome = workspace.chrome
        let initial = try XCTUnwrap(chrome.iconButtons[1])
        let original = try XCTUnwrap(initial.image)
        let other = try XCTUnwrap(chrome.iconButtons[2]?.image)
        let icon = try XCTUnwrap(HistoryIcon(rgba: Data(repeating: 255, count: 4096)))
        workspace.recordProfileIcon(icon, for: "example.com", url: try XCTUnwrap(URL(string: "https://elsewhere.com")))
        XCTAssertTrue(initial.image === original)
        workspace.recordProfileIcon(icon, for: "example.com", url: try XCTUnwrap(URL(string: "https://example.com")))
        XCTAssertTrue(chrome.iconButtons[1] === initial)
        XCTAssertFalse(initial.image === original)
        XCTAssertTrue(chrome.iconButtons[2]?.image === other)
        XCTAssertEqual(workspace.badges.artwork(for: .named("example.com")), .favicon(icon))
        XCTAssertEqual(workspace.selected?.profile, .personal)
        XCTAssertEqual(workspace.tabs.count, 1)
    }

    // spec[verify ui.button.icon]
    func testChooseProfileIconFromSidebarWithoutOpeningTheProfile() async throws {
        NativeTestApplication.start()
        let workspace = BrowserWorkspace(offscreen: true, size: NSSize(width: 420, height: 320))
        workspace.profiles = ["work"]
        workspace.show()
        defer { workspace.hide() }
        workspace.toggleSidebar()
        workspace.chrome.layoutSubtreeIfNeeded()
        let personal = try XCTUnwrap(workspace.currentDesktop)
        let edit = try XCTUnwrap(workspace.chrome.iconButtons[1])
        XCTAssertEqual(workspace.iconName(for: .named("work")), "auto")
        edit.performClick(nil)
        let sheet = try XCTUnwrap(workspace.window.attachedSheet)
        let picker = try XCTUnwrap(sheet.contentView as? ProfileIconPicker)
        XCTAssertFalse(sheet.canBecomeKey)
        XCTAssertEqual(picker.symbols.count, 64)
        XCTAssertTrue(picker.automatic.selected)
        XCTAssertFalse(picker.symbols.contains(where: \.selected))
        XCTAssertTrue(picker.bounds.contains(picker.domain.frame))
        if let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] {
            try NativeCheckpoint.write(view: picker, to: URL(fileURLWithPath: output).appendingPathComponent("browser-icon-picker.png"))
        }
        let chart = try XCTUnwrap(picker.symbols.first { $0.accessibilityLabel() == "Chart" })
        chart.performClick(nil)
        let deadline = ContinuousClock.now + .seconds(2)
        while workspace.window.attachedSheet != nil, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertNil(workspace.window.attachedSheet)
        XCTAssertEqual(workspace.iconName(for: .named("work")), "chart")
        XCTAssertTrue(workspace.currentDesktop === personal)
        try XCTUnwrap(workspace.chrome.iconButtons[1]).performClick(nil)
        let next = try XCTUnwrap(workspace.window.attachedSheet?.contentView as? ProfileIconPicker)
        XCTAssertFalse(next.automatic.selected)
        XCTAssertEqual(next.symbols.filter(\.selected).first?.accessibilityLabel(), "Chart")
        next.automatic.performClick(nil)
        let resetDeadline = ContinuousClock.now + .seconds(2)
        while workspace.window.attachedSheet != nil, ContinuousClock.now < resetDeadline { await Task.yield() }
        XCTAssertNil(workspace.window.attachedSheet)
        XCTAssertEqual(workspace.iconName(for: .named("work")), "auto")
        XCTAssertTrue(workspace.currentDesktop === personal)
        XCTAssertEqual(workspace.tabs.count, 1)
    }

    func testFaviconFollowsThePageWhileTheAgentWaits() async throws {
        NativeTestApplication.start()
        let workspace = BrowserWorkspace(offscreen: true)
        let tab = request("work")
        workspace.present(tab)
        workspace.show()
        defer { workspace.hide() }
        let page = try XCTUnwrap(tab.page)
        let url = try XCTUnwrap(URL(string: "https://example.org:8443/report?private=1"))
        try await loadPage(page, description: "Local page with a site icon") {
            page.loadSimulatedRequest(URLRequest(url: url), responseHTML: """
                <title>Report</title>
                <link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='32' height='32'%3E%3Ccircle cx='16' cy='16' r='14' fill='red'/%3E%3C/svg%3E">
                """)
        }
        let button = try XCTUnwrap(workspace.chrome.buttons.first)
        let deadline = ContinuousClock.now + .seconds(3)
        while !button.showsFavicon, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(button.showsFavicon)
        XCTAssertTrue(button.toolTip?.contains("Needs you") == true)
        XCTAssertEqual(workspace.chrome.origin.stringValue, "https://example.org:8443/report")
        XCTAssertEqual(tab.handoff?.footer.subtitleLabel.stringValue, "work")
        tab.handoff?.returnToAgent()
        XCTAssertTrue(button.showsFavicon)
        XCTAssertFalse(button.toolTip?.contains("Needs you") == true)
        _ = try await page.evaluateJavaScript("history.replaceState(null, '', '?sheet=2#summary')")
        XCTAssertEqual(page.url?.fragment, "summary")
        workspace.refresh()
        XCTAssertTrue(button.showsFavicon, "Switching sheets keeps the icon of the current document")
        _ = try await page.evaluateJavaScript("history.replaceState(null, '', '#inbox')")
        workspace.refresh()
        XCTAssertFalse(button.showsFavicon, "Private routes remain excluded")
        let next = try XCTUnwrap(URL(string: "https://other.example.org"))
        try await loadPage(page, description: "Second page without an icon") {
            page.loadSimulatedRequest(URLRequest(url: next), responseHTML: "<title>Next</title>")
        }
        workspace.refresh()
        XCTAssertFalse(button.showsFavicon)
        XCTAssertTrue(workspace.chrome.buttons.first === button)
    }

    func testDeferredElementPickerOwnsKeyboardWhenSelected() async throws {
        NativeTestApplication.start()
        let workspace = BrowserWorkspace(offscreen: true)
        let tab = request("work")
        let page = try XCTUnwrap(tab.page)
        defer { workspace.hide() }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/report"))
        try await loadPage(page, description: "Local report loaded") {
            page.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<button>Export</button>")
        }
        try tab.handoff?.beginElementPick(in: page, message: "Select a control.")
        let picker = try XCTUnwrap(tab.body.subviews.compactMap { $0 as? BrowserElementPicker }.first)
        XCTAssertTrue(tab.backing.firstResponder === picker)
        workspace.present(tab)
        XCTAssertTrue(workspace.window.firstResponder === picker)
    }

    private func capture(_ workspace: BrowserWorkspace, _ name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        let view = workspace.chrome
        view.layoutSubtreeIfNeeded()
        let bitmap = try NativeCheckpoint(size: view.bounds.size)
        try bitmap.draw(view, at: .zero)
        try bitmap.write(to: URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name))
    }

    // spec[verify ui.design.shared-language]
    func testLibraryAndCompactProfileListLeaveTheRequestOpen() throws {
        NativeTestApplication.start()
        let workspace = BrowserWorkspace(offscreen: true)
        workspace.configureDesktop = { $0.makeSettingsView = { _ in NSView() } }
        var requested = false
        workspace.allowAgents = { requested = true }
        workspace.profiles = ["default", "github-work", "hn", "notes.example.com", "work"]
        workspace.show()
        defer { workspace.hide() }
        let window = workspace.window
        let personal = try XCTUnwrap(workspace.currentDesktop)
        workspace.chrome.layoutSubtreeIfNeeded()
        XCTAssertTrue(workspace.chrome.showsSidebar)
        XCTAssertEqual(workspace.chrome.rows.count, 6)
        XCTAssertEqual(workspace.badges.artwork(for: .named("github-work")), .mark("github"))
        XCTAssertEqual(workspace.badges.artwork(for: .named("hn")), .mark("hackernews"))
        XCTAssertEqual(workspace.chrome.iconButtons[2]?.image?.size, NSSize(width: 20, height: 20))
        let welcome = try XCTUnwrap(personal.home.welcome)
        XCTAssertFalse(welcome.isHidden)
        welcome.action.performClick(nil)
        XCTAssertTrue(requested)
        try capture(workspace, "browser-profiles.png")
        window.setContentSize(NSSize(width: 420, height: 420))
        workspace.chrome.layoutSubtreeIfNeeded()
        XCTAssertFalse(workspace.chrome.showsSidebar)
        XCTAssertEqual(workspace.chrome.stage.bounds.width, 420)
        try capture(workspace, "browser-compact.png")
        workspace.toggleSidebar()
        workspace.chrome.layoutSubtreeIfNeeded()
        XCTAssertTrue(workspace.chrome.showsSidebar)
        try capture(workspace, "browser-compact-profiles.png")
        workspace.allowAgents = nil
        XCTAssertEqual(welcome.action.accessibilityLabel(), "Copy request")
        workspace.profiles = (1...25).map { "fixture-\($0)" }
        XCTAssertEqual(workspace.chrome.rows.count, 26)
        XCTAssertTrue(personal.addressField.window === window)
        XCTAssertTrue(personal.home.window === window)
        XCTAssertFalse(personal.open(try XCTUnwrap(URL(string: "file:///private/example"))))
        let held = request("work")
        workspace.present(held)
        workspace.chrome.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(workspace.chrome.stage.bounds.width, 560)
        XCTAssertFalse(workspace.chrome.showsSidebar)
        workspace.library(settings: true)
        XCTAssertTrue(workspace.currentDesktop === personal)
        XCTAssertTrue(personal.showingSettings)
        XCTAssertTrue(held.handoff?.isActive == true)
        workspace.library(settings: false)
        XCTAssertTrue(personal.showingHistory)
        workspace.newTab(in: .personal)
        XCTAssertEqual(workspace.tabs.count, 3)
        XCTAssertFalse(workspace.currentDesktop === personal)
        workspace.closeCurrent()
        XCTAssertTrue(held.page?.window === window)
        workspace.hide()
        XCTAssertEqual(held.handoff?.result?.status, "cancelled")
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(workspace.tabs.isEmpty)
    }
}
