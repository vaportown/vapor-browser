// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import WebKit

/// A tab window for a viewed page. While a view controls the page, the window reports
/// itself key so WebKit treats the page as focused, and it can never become key, so
/// AppKit never moves the host's keyboard focus or activates the app. This override is
/// behind the same build flag as injection.
@MainActor
public final class RemoteViewHostWindow: NSWindow {
    /// Set by the view while a viewer controls the page.
    public var presentsAsKey = false {
        didSet {
            guard presentsAsKey != oldValue else { return }
            // WebKit refreshes its active state from these notifications. They are posted
            // for this window alone; AppKit's own key window does not change.
            NotificationCenter.default.post(name: presentsAsKey ? NSWindow.didBecomeKeyNotification
                                                                : NSWindow.didResignKeyNotification, object: self)
        }
    }

    public override var isKeyWindow: Bool { presentsAsKey || super.isKeyWindow }
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// A web view that never shows a context menu while it is viewed.
@MainActor
public final class RemoteViewWebView: WKWebView {
    public var suppressesContextMenu = true
    public private(set) var suppressedMenus = 0

    public override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        if suppressesContextMenu {
            menu.removeAllItems()
            suppressedMenus += 1
        }
        super.willOpenMenu(menu, with: event)
    }
}

/// What the host tells a viewer about interface the page asked for outside its pixels.
public enum RemoteViewNotice: Equatable, Sendable {
    case dialog(kind: String, message: String, origin: String)
    case permissionDenied(kind: String, origin: String)
    case fileRequested(multiple: Bool, origin: String)
    case picker(id: Int, kind: String, value: String, options: [String])
    case focus(kind: String, sensitive: Bool)
    case contextMenuSuppressed
    case damage(kinds: [String])
    /// The page's DOM changed; sent without waiting for an animation frame.
    case mutated
}

/// Answers the page's dialogs, permission requests, and file requests during a view.
/// With no controlling viewer, dialogs behave as the browser's agent tabs do today:
/// `alert` is dismissed, `confirm` is answered `false`, and `prompt` gets no text.
@MainActor
public final class RemoteViewNativeUI: NSObject, WKUIDelegate, WKScriptMessageHandler {
    public typealias DialogAnswer = (confirmed: Bool, text: String?)

    /// Notices in the order they happened.
    public private(set) var notices: [RemoteViewNotice] = []
    public var onNotice: (@MainActor (RemoteViewNotice) -> Void)?
    /// The tab's injector learns the focused field's kind from the view script.
    public weak var injector: RemoteViewInjector?
    /// Set while a viewer controls the page; returns the viewer's answer.
    public var controllingViewer: ((RemoteViewNotice) async -> DialogAnswer)?
    /// Supplies files the viewer chose; `nil` cancels the request.
    public var filesFromViewer: (() async -> [URL]?)?

    private static let messageLimit = 1024

    private func notify(_ notice: RemoteViewNotice) {
        if case let .focus(kind, _) = notice { injector?.focusKind = kind }
        notices.append(notice)
        onNotice?(notice)
    }

    private static func origin(_ frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin
        return origin.port == 0 ? "\(origin.protocol)://\(origin.host)" : "\(origin.protocol)://\(origin.host):\(origin.port)"
    }

    private func dialog(_ kind: String, _ message: String, _ frame: WKFrameInfo) async -> DialogAnswer? {
        let notice = RemoteViewNotice.dialog(kind: kind, message: String(message.prefix(Self.messageLimit)),
                                             origin: Self.origin(frame))
        notify(notice)
        guard let viewer = controllingViewer else { return nil }
        return await viewer(notice)
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async {
        _ = await dialog("alert", message, frame)
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await dialog("confirm", message, frame)?.confirmed ?? false
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                        defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let answer = await dialog("prompt", prompt, frame), answer.confirmed else { return nil }
        return answer.text
    }

    public func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        let kind = switch type {
        case .camera: "camera"
        case .microphone: "microphone"
        case .cameraAndMicrophone: "camera-and-microphone"
        @unknown default: "media"
        }
        notify(.permissionDenied(kind: kind, origin: Self.origin(frame)))
        return .deny
    }

    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        notify(.fileRequested(multiple: parameters.allowsMultipleSelection, origin: Self.origin(frame)))
        guard let viewer = filesFromViewer else { return nil }
        return await viewer()
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.world.name == RemoteViewPageScript.worldName,
              let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "damage":
            notify(.damage(kinds: body["kinds"] as? [String] ?? []))
        case "focus":
            notify(.focus(kind: body["kind"] as? String ?? "", sensitive: body["sensitive"] as? Bool ?? false))
        case "picker":
            let options = (body["options"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String }
            notify(.picker(id: (body["id"] as? NSNumber)?.intValue ?? 0, kind: body["kind"] as? String ?? "",
                           value: body["value"] as? String ?? "", options: options))
        case "mutated":
            notify(.mutated)
        case "contextmenu-suppressed":
            notify(.contextMenuSuppressed)
        default:
            break
        }
    }
}

/// Closes any menu still tracking in this process after `limit`. A menu's tracking runs a
/// nested event loop on the main thread; nobody remote can see or close it.
@MainActor
public final class RemoteViewMenuWatchdog {
    public let limit: TimeInterval
    public private(set) var cancelled = 0
    private var observer: NSObjectProtocol?

    public init(limit: TimeInterval = 2) {
        self.limit = limit
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                          object: nil, queue: nil) { [weak self] note in
            let menu = WeakMenu(menu: note.object as? NSMenu)
            MainActor.assumeIsolated { self?.watch(menu) }
        }
    }

    private struct WeakMenu: @unchecked Sendable {
        weak var menu: NSMenu?
    }

    private func watch(_ tracked: WeakMenu) {
        guard tracked.menu != nil else { return }
        let timer = Timer(timeInterval: limit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let menu = tracked.menu else { return }
                menu.cancelTrackingWithoutAnimation()
                self?.cancelled += 1
            }
        }
        // Common modes include the event-tracking mode the menu's loop runs in.
        RunLoop.main.add(timer, forMode: .common)
    }

    public func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}
#endif
