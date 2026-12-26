// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit
import XCTest
@testable import VaporBrowserUI

@MainActor
final class BrowserWorkspaceTests: XCTestCase {
    private func request(_ name: String) -> BrowserWorkspace.Tab {
        let window = HandoffWindow(contentRect: NSRect(x: -12000, y: -12000, width: 880, height: 680),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.offscreen = true
        window.isReleasedWhenClosed = false
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: .zero, configuration: configuration)
        let footer = installHandoffContentView(in: window, webView: page, profile: name,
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
        let first = request("work"), second = request("other")
        let window = workspace.window
        workspace.present(first)
        workspace.show()
        defer { workspace.hide() }
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(workspace.present(second, select: false))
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
        first.mayLeave = { false }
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
        workspace.choose(.named("work"))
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
        workspace.profiles = ["default", "work"]
        workspace.show()
        defer { workspace.hide() }
        let window = workspace.window
        let personal = try XCTUnwrap(workspace.currentDesktop)
        workspace.chrome.layoutSubtreeIfNeeded()
        XCTAssertTrue(workspace.chrome.showsSidebar)
        XCTAssertEqual(workspace.chrome.rows.count, 3)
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
