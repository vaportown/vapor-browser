import AppKit
import WebKit

/// A person-operated browser window. Its caller supplies the dedicated website data store.
@MainActor
public final class DesktopBrowserWindowController: NSObject, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    let window: NSWindow
    let addressField = NSTextField()
    let statusLabel = NSTextField(labelWithString: "")
    let toolbar = NSView()
    let webView: WKWebView

    private let offscreen: Bool
    private let loadRequest: @MainActor (WKWebView, URLRequest) -> WKNavigation?
    private var navigation: WKNavigation?
    private var committedURL: URL?
    private var addressObservation: NSKeyValueObservation?
    private let backButton: HandoffActionButton
    private let forwardButton: HandoffActionButton

    public convenience init(dataStore: WKWebsiteDataStore, offscreen: Bool = false) {
        self.init(dataStore: dataStore, offscreen: offscreen) { $0.load($1) }
    }

    init(
        dataStore: WKWebsiteDataStore,
        offscreen: Bool,
        loadRequest: @escaping @MainActor (WKWebView, URLRequest) -> WKNavigation?
    ) {
        self.offscreen = offscreen
        self.loadRequest = loadRequest
        let rect = NSRect(x: 0, y: 0, width: 1060, height: 720)
        let window = DesktopBrowserWindow(rect: rect, offscreen: offscreen)
        self.window = window
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        backButton = Self.navigationButton(title: "‹", accessibilityLabel: "Go Back")
        forwardButton = Self.navigationButton(title: "›", accessibilityLabel: "Go Forward")
        super.init()

        window.title = "Vapor Browser"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 420, height: 280)
        window.initialFirstResponder = addressField
        window.focusAddress = { [weak self] in self?.focusAddress() }
        if offscreen {
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        } else {
            window.center()
        }

        addressField.target = self
        addressField.action = #selector(submitAddress)
        addressField.delegate = self
        backButton.target = self
        backButton.action = #selector(goBack)
        forwardButton.target = self
        forwardButton.action = #selector(goForward)
        backButton.isEnabled = false
        forwardButton.isEnabled = false

        installContent()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        addressObservation = webView.observe(\.url) { [weak self] _, _ in
            // Same-document navigation can change the address without committing a page.
            Task { @MainActor [weak self] in
                guard let self, self.navigation == nil, !self.webView.isLoading else { return }
                self.updateSameDocumentAddress()
            }
        }
    }

    public var isVisible: Bool { window.isVisible || window.isMiniaturized }

    public func show() {
        if offscreen {
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
            window.orderBack(nil)
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
            return
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    public func hide() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderOut(nil)
    }

    public static func accepts(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            return false
        }
        return true
    }

    @discardableResult
    public func open(_ url: URL) -> Bool {
        guard Self.accepts(url) else { return false }
        if addressField.currentEditor() != nil { window.makeFirstResponder(nil) }
        addressField.stringValue = url.absoluteString
        // A newly typed destination must never label an older, still interactive document.
        webView.isHidden = committedURL != nil
        setStatus("")
        navigation = loadRequest(webView, URLRequest(url: url))
        return true
    }

    @objc func submitAddress() {
        let input = addressField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination = input.contains("://") ? input : "https://\(input)"
        guard let url = URL(string: destination), open(url) else {
            setStatus("Enter a valid HTTP or HTTPS address.")
            focusAddress()
            return
        }
    }

    @objc private func goBack() {
        navigation = webView.goBack()
    }

    @objc private func goForward() {
        navigation = webView.goForward()
    }

    private func focusAddress() {
        window.makeFirstResponder(addressField)
        addressField.currentEditor()?.selectAll(nil)
    }

    public func controlTextDidEndEditing(_ notification: Notification) {
        // NSTextField also sends its Return action when ending an edit.
        Task { @MainActor [weak self] in
            guard let self, self.navigation == nil, !self.webView.isHidden else { return }
            self.updateAddress()
        }
    }

    private func installContent() {
        let root = NSView()
        root.wantsLayer = true
        root.layerContentsRedrawPolicy = .onSetNeedsDisplay
        root.layer?.backgroundColor = NSColor(srgbRed: 0.118, green: 0.122, blue: 0.133, alpha: 1).cgColor
        window.contentView = root

        toolbar.wantsLayer = true
        toolbar.layerContentsRedrawPolicy = .onSetNeedsDisplay
        toolbar.layer?.backgroundColor = root.layer?.backgroundColor
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let addressSurface = NSView()
        addressSurface.wantsLayer = true
        addressSurface.layerContentsRedrawPolicy = .onSetNeedsDisplay
        addressSurface.layer?.backgroundColor = NSColor(white: 1, alpha: 0.055).cgColor
        addressSurface.layer?.borderColor = NSColor(white: 1, alpha: 0.19).cgColor
        addressSurface.layer?.borderWidth = 1
        addressSurface.layer?.cornerRadius = 7
        addressSurface.layer?.cornerCurve = .continuous
        addressSurface.translatesAutoresizingMaskIntoConstraints = false

        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        addressField.font = font
        addressField.textColor = NSColor(white: 0.94, alpha: 1)
        addressField.placeholderAttributedString = NSAttributedString(
            string: "Enter a web address",
            attributes: [.font: font, .foregroundColor: NSColor(white: 0.68, alpha: 1)]
        )
        addressField.setAccessibilityLabel("Web address")
        addressField.isBordered = false
        addressField.isBezeled = false
        addressField.drawsBackground = false
        addressField.usesSingleLineMode = true
        addressField.lineBreakMode = .byTruncatingTail
        addressField.focusRingType = .none
        addressField.appearance = NSAppearance(named: .darkAqua)
        addressField.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = NSColor(srgbRed: 0.96, green: 0.76, blue: 0.48, alpha: 1)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isHidden = true

        let row = NSStackView(views: [backButton, forwardButton, addressSurface])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        let controls = NSStackView(views: [row, statusLabel])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 6
        controls.translatesAutoresizingMaskIntoConstraints = false

        webView.wantsLayer = true
        webView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        webView.translatesAutoresizingMaskIntoConstraints = false

        addressSurface.addSubview(addressField)
        toolbar.addSubview(controls)
        root.addSubview(toolbar)
        root.addSubview(webView)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            controls.topAnchor.constraint(equalTo: toolbar.topAnchor, constant: 10),
            controls.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: -10),
            controls.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -12),
            row.widthAnchor.constraint(equalTo: controls.widthAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor),
            addressSurface.heightAnchor.constraint(equalToConstant: 34),
            addressField.leadingAnchor.constraint(equalTo: addressSurface.leadingAnchor, constant: 10),
            addressField.trailingAnchor.constraint(equalTo: addressSurface.trailingAnchor, constant: -10),
            addressField.centerYAnchor.constraint(equalTo: addressSurface.centerYAnchor),
            webView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
    }

    private static func navigationButton(title: String, accessibilityLabel: String) -> HandoffActionButton {
        let button = HandoffActionButton(
            title: title,
            font: NSFont.systemFont(ofSize: 20, weight: .medium),
            textColor: NSColor(white: 0.94, alpha: 1),
            backgroundColor: NSColor(white: 1, alpha: 0.065),
            hoverBackgroundColor: NSColor(white: 1, alpha: 0.13),
            highlightedBackgroundColor: NSColor(white: 1, alpha: 0.20),
            horizontalPadding: 0
        )
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = accessibilityLabel
        button.widthAnchor.constraint(equalToConstant: 34).isActive = true
        return button
    }

    private func setStatus(_ status: String) {
        statusLabel.stringValue = status
        statusLabel.isHidden = status.isEmpty
    }

    private func updateAddress() {
        guard addressField.currentEditor() == nil, let committedURL else { return }
        addressField.stringValue = committedURL.absoluteString
    }

    private func updateSameDocumentAddress() {
        guard let url = webView.url, Self.accepts(url), !webView.isHidden,
              let committedURL, let old = URLComponents(url: committedURL, resolvingAgainstBaseURL: false),
              let new = URLComponents(url: url, resolvingAgainstBaseURL: false),
              new.scheme == old.scheme, new.host == old.host, new.port == old.port else { return }
        self.committedURL = url
        updateAddress()
    }

    private func updateHistory() {
        backButton.isEnabled = webView.canGoBack
        forwardButton.isEnabled = webView.canGoForward
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if action.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        guard let url = action.request.url, Self.accepts(url) else {
            decisionHandler(.cancel)
            setStatus("This window opens HTTP and HTTPS addresses.")
            return
        }
        decisionHandler(.allow)
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if action.navigationType == .linkActivated, let url = action.request.url { open(url) }
        return nil
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        self.navigation = navigation
        setStatus("")
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard self.navigation === navigation, let url = webView.url, Self.accepts(url) else { return }
        if addressField.currentEditor() != nil { window.makeFirstResponder(nil) }
        committedURL = url
        updateAddress()
        webView.isHidden = false
        if window.firstResponder === window { window.makeFirstResponder(webView) }
        updateHistory()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard self.navigation === navigation else { return }
        self.navigation = nil
        updateSameDocumentAddress()
        updateHistory()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showLoadError(navigation, error: error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showLoadError(navigation, error: error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        navigation = nil
        setStatus("The page closed unexpectedly. Press Return in the address field to reopen it.")
        focusAddress()
    }

    private func showLoadError(_ failedNavigation: WKNavigation?, error: Error) {
        guard navigation === failedNavigation else { return }
        navigation = nil
        // After a failed provisional load the previous document may still exist underneath.
        // Keep it hidden when the address field is showing the failed destination.
        let failure = error as NSError
        if failure.domain != NSURLErrorDomain || failure.code != NSURLErrorCancelled || statusLabel.isHidden {
            setStatus("Couldn’t open the page. Check the address and try again.")
        }
        focusAddress()
        updateHistory()
    }
}

@MainActor
private final class DesktopBrowserWindow: NSWindow {
    let offscreen: Bool
    var focusAddress: (() -> Void)?

    init(rect: NSRect, offscreen: Bool) {
        self.offscreen = offscreen
        super.init(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
    }

    override var canBecomeKey: Bool { !offscreen && super.canBecomeKey }
    override var canBecomeMain: Bool { !offscreen && super.canBecomeMain }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        offscreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "l" {
            focusAddress?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
