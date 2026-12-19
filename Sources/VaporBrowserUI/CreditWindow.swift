// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporViewport
import WebKit

/// A window owned by a single invocation of the CLI. Never construct a browser
/// engine, login profile, script bridge, history session, or agent tab here.
@MainActor
public final class CreditWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    static let start = URL(string: "https://openrouter.ai/settings/credits")!
    private static let hosts: Set<String> = [
        "openrouter.ai", "www.openrouter.ai", "accounts.openrouter.ai", "auth.openrouter.ai",
        "checkout.stripe.com", "billing.stripe.com", "buy.stripe.com", "pay.stripe.com",
        "link.com", "checkout.link.com", "pay.coinbase.com",
    ]

    // An issuer can challenge the person in a payment frame. Unrecognized
    // top-level redirects always require a separate browser.
    static func allows(_ url: URL?, mainFrame: Bool) -> Bool {
        guard let url else { return false }
        if !mainFrame, url.absoluteString == "about:blank" { return true }
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host, !host.isEmpty else { return false }
        guard host.lowercased() != "accounts.google.com" else { return false }
        return !mainFrame || hosts.contains(host.lowercased())
    }

    let window: NSWindow
    let page: WKWebView
    let origin = BrowserSurface.label("Opening OpenRouter…", size: 12, weight: .medium, mono: true)
    let message = BrowserSurface.label("Check the account before paying.", size: 12, color: BrowserSurface.muted)
    let other = BrowserActionButton(title: "Use another browser", compact: true)
    let done = BrowserActionButton(title: "Close", compact: true)
    private var outcome: Int32 = 0
    var finish: ((Int32) -> Void)?

    public static func run() -> Int32 {
        let app = NSApplication.shared
        let controller = CreditWindow(offscreen: false)
        controller.finish = { _ in app.stop(nil) }
        app.setActivationPolicy(.regular)
        controller.window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        controller.page.load(URLRequest(url: start))
        app.run()
        if controller.outcome == 3 {
            FileHandle.standardError.write(Data("Open \(start.absoluteString) in a private browser window.\n".utf8))
        }
        return controller.outcome
    }

    // spec[impl ui.surfaces.shared]
    init(offscreen: Bool) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        page = WKWebView(frame: .zero, configuration: configuration)
        page.isInspectable = false
        page.allowsLinkPreview = false
        let frame = NSRect(x: 0, y: 0, width: 940, height: 710)
        let browser = DesktopBrowserWindow(rect: frame, offscreen: offscreen)
        window = browser
        super.init()
        page.navigationDelegate = self
        page.uiDelegate = self
        VaporWindowChrome.configure(window, title: "Private checkout", background: BrowserSurface.panel,
                                    toolbarID: "VaporPrivateCheckout")
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 480, height: 340)
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        browser.handleShortcut = { [weak self] event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w", "q": self?.window.close()
            default: return false
            }
            return true
        }
        let root = NSView(frame: frame)
        BrowserSurface.layer(root, color: BrowserSurface.panel)
        window.contentView = root
        let metrics = VaporWindowChrome.metrics(in: window)
        let caption = BrowserSurface.label("Private checkout", size: 12, weight: .medium, color: BrowserSurface.muted)
        caption.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [origin, page, caption, other, message, done] as [NSView] {
            view.wantsLayer = true
            view.layerContentsRedrawPolicy = .onSetNeedsDisplay
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        other.target = self
        other.action = #selector(switchBrowser)
        done.target = self
        done.action = #selector(close)
        origin.lineBreakMode = .byTruncatingHead
        origin.setContentHuggingPriority(.defaultLow, for: .horizontal)
        origin.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        message.setContentHuggingPriority(.defaultLow, for: .horizontal)
        caption.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: metrics.buttonsInset),
            caption.centerYAnchor.constraint(equalTo: root.topAnchor, constant: metrics.height / 2),
            origin.centerYAnchor.constraint(equalTo: caption.centerYAnchor),
            origin.leadingAnchor.constraint(equalTo: caption.trailingAnchor, constant: 16),
            origin.trailingAnchor.constraint(equalTo: done.leadingAnchor, constant: -12),
            done.centerYAnchor.constraint(equalTo: caption.centerYAnchor),
            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            done.heightAnchor.constraint(equalToConstant: 28),
            done.widthAnchor.constraint(equalToConstant: 68),
            page.topAnchor.constraint(equalTo: root.topAnchor, constant: metrics.height),
            page.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            other.topAnchor.constraint(equalTo: page.bottomAnchor, constant: 10),
            other.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            other.heightAnchor.constraint(equalToConstant: 28),
            other.widthAnchor.constraint(equalToConstant: 168),
            other.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            message.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            message.centerYAnchor.constraint(equalTo: other.centerYAnchor),
            message.trailingAnchor.constraint(equalTo: other.leadingAnchor, constant: -8),
        ])
        if offscreen { window.setFrameOrigin(NSPoint(x: -12000, y: -12000)) }
        else { window.center() }
    }

    @objc private func close() { window.close() }

    /// Exit status 3 requests the fixed credits page elsewhere. It never
    /// replays a navigation, submits a payment, or asserts that one succeeded.
    @objc private func switchBrowser() {
        outcome = 3
        window.close()
    }

    public func windowWillClose(_ notification: Notification) {
        page.stopLoading()
        page.navigationDelegate = nil
        page.uiDelegate = nil
        let callback = finish
        finish = nil
        callback?(outcome)
    }

    func unavailable() {
        message.stringValue = "Try a different browser to continue."
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let main = action.targetFrame?.isMainFrame ?? true
        guard !action.shouldPerformDownload, Self.allows(action.request.url, mainFrame: main) else {
            if main || action.request.url?.host?.lowercased() == "accounts.google.com" { unavailable() }
            return .cancel
        }
        if action.targetFrame == nil {
            if action.navigationType == .linkActivated, action.request.httpMethod == "GET" {
                webView.load(action.request)
            } else { unavailable() }
            return .cancel
        }
        return .allow
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.canShowMIMEType, Self.allows(response.response.url, mainFrame: response.isForMainFrame) else {
            if response.isForMainFrame { unavailable() }
            return .cancel
        }
        return .allow
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard Self.allows(webView.url, mainFrame: true), let host = webView.url?.host else {
            webView.stopLoading()
            unavailable()
            return
        }
        origin.stringValue = host
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { unavailable() }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        unavailable()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { unavailable() }

    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        completionHandler(nil)
    }
}
