// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import AppKit
import VaporTabLink
import WebKit

/// The only image source is the leased web view. Page actions operate on visible
/// controls in an isolated content world. No events enter the Mac's input system.
/// spec[impl view.remote.input-confined]
@MainActor
@available(macOS 26, *)
final class PhoneWebPage {
    enum Failure: Error { case unsupported }

    private let view: WKWebView
    private let origin: String
    private var session = UUID().uuidString
    private var loading = false
    private var bound = false
    private let document: PhonePageBridge
    private var size: CGSize?
    private var scale: CGFloat?
    private var closed = false
    private let localWatch: (@MainActor () -> Bool)?

    init(view: WKWebView, document: PhonePageBridge, origin: String, localWatch: (@MainActor () -> Bool)? = nil) {
        self.localWatch = localWatch
        self.document = document
        self.view = view
        self.origin = origin
    }

    func begin() async throws {
        try check()
        size = view.bounds.size
        scale = view.window?.backingScaleFactor
        try await bind()
    }

    #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
    private var interactive = false
    private var capture: (id: UUID, session: String, stamp: String)?

    /// Never rebind a running Watch to a more permissive page.
    func beginInteraction() async throws {
        try check()
        guard localWatch != nil, !interactive, !bound, size == nil, !loading else { throw TabLinkError.unauthorized }
        interactive = true
        size = view.bounds.size
        scale = view.window?.backingScaleFactor
        let token = session
        let installed = try await document.beginInteraction(view, key: token, origin: origin) {
            try self.check()
            guard token == self.session else { throw TabLinkError.expired }
        }
        try check()
        guard installed, token == session else { throw Failure.unsupported }
        bound = true
    }

    func control(hold: BrowserWatchHold,
                 takeSigner: @escaping @MainActor () throws -> TabInteractionHost.Signer) throws -> TabInteractionHost {
        guard hold.selection.viewer.device == .mac else { throw TabLinkError.unauthorized }
        let input = try controls(hold)
        return TabInteractionHost(takeTapAndScrollSigner: takeSigner,
            current: input.current, captureID: input.capture, apply: input.apply)
    }

    #if VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport)
    func installPhoneControl(hold: BrowserWatchHold) throws {
        guard hold.selection.viewer.device == .iPhone else { throw TabLinkError.unauthorized }
        let input = try controls(hold)
        try hold.installPhone(current: input.current, captureID: input.capture, apply: input.apply)
    }
    #endif

    private struct Controls {
        let current: @MainActor () -> Bool
        let capture: @MainActor () -> UUID?
        let apply: @MainActor (TabInteractionAction, UUID, ContinuousClock.Instant) async throws -> Void
    }

    private func controls(_ hold: BrowserWatchHold) throws -> Controls {
        guard interactive, bound, hold.valid() else { throw TabLinkError.unauthorized }
        let token = session
        return Controls(current: { [weak self, weak hold] in
            guard let self, bound, !loading, session == token, hold?.valid() == true else { return false }
            do { try check(); return true } catch { return false }
        }, capture: { [weak self] in self?.capture?.id }, apply: { [weak self, weak hold] action, id, deadline in
            guard let self, let capture, capture.session == token, id == capture.id, hold?.valid() == true,
                  session == token, bound, !loading else { throw TabLinkError.expired }
            self.capture = nil
            try check()
            try await document.channel.act(action, key: token, expected: capture.stamp, by: deadline)
            try check()
            guard hold?.valid() == true, session == token, bound, !loading else { throw TabLinkError.expired }
        })
    }
    #endif

    func navigationStarted() {
        loading = true
        bound = false
        retireDocument()
        session = UUID().uuidString
    }

    func navigationFinished() {
        loading = false
    }

    private func bind() async throws {
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        guard !interactive else { throw TabLinkError.unauthorized }
        #endif
        let token = session
        let installed = try await document.begin(view, key: token, origin: origin, localWatch: localWatch != nil) {
            try self.check()
            guard token == self.session else { throw TabLinkError.expired }
        }
        try check()
        guard token == session, installed else { throw Failure.unsupported }
        bound = true
    }

    private func check() throws {
        // The original Browser window can be covered by the authenticated
        // foreground viewer. A hidden, off-Space or minimized source never qualifies.
        guard localWatch?() != false, !closed, !Task.isCancelled, !view.isLoading, !view.isHiddenOrHasHiddenAncestor,
              view.cameraCaptureState == .none, view.microphoneCaptureState == .none,
              view.window?.isVisible == true, view.window?.isMiniaturized == false,
              let window = view.window, window.attachedSheet == nil, window.screen != nil, window.alphaValue > 0,
              (window.occlusionState.contains(.visible) || (localWatch != nil && window.isOnActiveSpace && !NSApp.isHidden)),
              window.visibleFrameIntersectsScreen,
              view.bounds.width > 0, view.bounds.height > 0,
              size == nil || size == view.bounds.size,
              scale == nil || scale == window.backingScaleFactor,
              PhoneOffer.origin(of: view.url) == origin else { throw TabLinkError.unavailable }
    }

    private func stamp() async throws -> String {
        try check()
        let value = try await document.channel.call("stamp", key: session)
        try check()
        guard value.hasPrefix(session + "/") else { throw Failure.unsupported }
        return value
    }

    func capture() async throws -> PhonePicture? {
        guard localWatch == nil else { throw TabLinkError.unauthorized }
        guard let result = try await stablePicture() else { return nil }
        let data = try await PhonePicture.jpeg(result.image)
        guard result.token == session else { return nil }
        try check()
        return PhonePicture(jpeg: data, width: result.image.width, height: result.image.height,
                            stamp: result.stamp, pixels: result.image)
    }

    func watchPicture() async throws -> CGImage {
        guard bound, let result = try await stablePicture(), bound, session == result.token
        else { throw TabLinkError.expired }
        try check()
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        if interactive { capture = (UUID(), result.token, result.stamp) }
        #endif
        return result.image
    }

    private func stablePicture() async throws -> (token: String, stamp: String, image: CGImage)? {
        if loading || view.isLoading { return nil }
        let token = session
        do {
            try check()
            if !bound { try await bind() }
            for _ in 0..<3 {
                let before = try await stamp()
                let image = try await snapshot()
                if token != session { return nil }
                let after = try await stamp()
                guard before == after else { continue }
                return (token, after, image)
            }
            return nil
        } catch where !closed && (token != session || loading) {
            return nil
        }
    }

    private func snapshot() async throws -> CGImage {
        let config = WKSnapshotConfiguration()
        config.rect = view.bounds
        // Cap the longest edge before WebKit allocates the image, including Retina scaling.
        let factor = min(1, 1_536 / (max(view.bounds.width, view.bounds.height) * (scale ?? 2)))
        config.snapshotWidth = NSNumber(value: Double(max(1, floor(view.bounds.width * factor))))
        config.afterScreenUpdates = true
        let snapshot = try await view.takeSnapshot(configuration: config)
        try check()
        guard let image = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil),
              image.width <= 2048, image.height <= 2048 else { throw TabLinkError.unavailable }
        return image
    }

    func apply(_ command: TabCommand, to picture: PhonePicture) async throws {
        guard localWatch == nil else { throw TabLinkError.unauthorized }
        guard !loading, bound, picture.stamp.hasPrefix(session + "/") else { return }
        try check()
        let token = session
        var args: [String: Any] = ["expected": picture.stamp,
                                   "expiry": Date().addingTimeInterval(PhoneDocumentChannel.inputLifetime).timeIntervalSince1970 * 1000]
        switch command {
        case .tap(let x, let y, _):
            args["x"] = x
            args["y"] = y
            args["scroll"] = 0
        case .scroll(let fraction, _):
            args["x"] = 0
            args["y"] = 0
            args["scroll"] = fraction
        default:
            throw TabLinkError.invalid
        }
        do {
            let ok = try await document.channel.call("apply", key: token, arguments: args)
            if token != session || view.isLoading { return }
            try check()
            guard ok == "ok" else { throw Failure.unsupported }
        } catch where !closed && (token != session || loading) {
            // A same-origin navigation consumed the click. Never send it twice.
            return
        }
    }

    func stop() {
        closed = true
        retireDocument()
    }

    private func retireDocument() {
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        capture = nil
        #endif
        document.channel.stop(session)
    }

    #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
    private static let allowInteraction = "true"
    #else
    private static let allowInteraction = "false"
    #endif

    // Only the isolated main frame waits for commands. It starts observing layout
    // after the Mac approves the origin and never reads text or field values.
    static let script = #"""
    (() => {
        if (location.protocol !== "https:") return;
        const bind = (session, origin, localWatch, interactive) => {
            const doc = document;
            if (location.origin !== origin || !doc.body ||
                !['text/html', 'application/xhtml+xml'].includes(doc.contentType)) return null;
            let address = location.href, version = 0;
            const sensitive = [
                'input[type="password" i]', 'input[autocomplete~="one-time-code" i]',
                'input[autocomplete*="cc-" i]', 'input[autocomplete*="password" i]',
                'input[autocomplete~="username" i]', 'input[autocomplete~="webauthn" i]',
                'input[type="file" i]', 'iframe', 'frame', 'embed', 'object'
            ].join(',');
            const observer = new MutationObserver(() => { ++version });
            const stamp = token => {
                if (token !== session || doc !== document ||
                    location.origin !== origin ||
                    (doc.visibilityState !== "visible" && !((interactive || localWatch) && doc.visibilityState === "hidden")) ||
                    (interactive && doc.getAnimations().some(a => a.pending || a.playState === "running")) ||
                    doc.querySelector(sensitive) || doc.fullscreenElement || doc.pictureInPictureElement) return null;
                if (address !== location.href) { address = location.href; ++version; }
                if (observer.takeRecords().length) ++version;
                return [session, version, innerWidth, innerHeight, scrollX, scrollY, devicePixelRatio].join('/');
            };
            if (stamp(session) === null) return null;
            observer.observe(doc, {subtree:true, attributes:true, characterData:true, childList:true});
            return {
                stamp,
                apply(token, expected, x, y, scroll, expiry) {
                    if (localWatch) return false;
                    if (interactive && (!Number.isFinite(expiry) || expiry > Date.now() + 750 ||
                        !Number.isFinite(x) || !Number.isFinite(y) || !Number.isFinite(scroll) ||
                        (scroll !== 0 && (x !== 0 || y !== 0)) ||
                        !navigator.userActivation || navigator.userActivation.isActive)) return false;
                    if (Date.now() >= expiry || stamp(token) !== expected) return !interactive;
                    if (scroll) {
                        if (!Number.isFinite(scroll) || Math.abs(scroll) > 1) return false;
                        scrollBy({top: scroll * innerHeight, behavior: 'instant'});
                        return true;
                    }
                    if (!(x >= 0 && x < 1 && y >= 0 && y < 1)) return false;
                    const hit = doc.elementFromPoint(x * innerWidth, y * innerHeight);
                    if (!hit || hit.closest('input,textarea,select,label,form,[contenteditable],dialog,video,audio')) return false;
                    const el = hit.closest('button,a[href],summary,[role="button"]');
                    if (!el) return !interactive;
                    if (!(el instanceof HTMLElement) || el.shadowRoot || el.closest('[inert],[hidden],[aria-disabled=true]') ||
                        el.matches(':disabled,[download],[popovertarget],[form],[formaction]') ||
                        !el.checkVisibility({checkOpacity:true, checkVisibilityCSS:true})) return false;
                    if (el.localName === 'a' && (el.origin !== origin || (el.target && el.target !== '_self'))) return false;
                    if (interactive && el.localName === "a" && (el.protocol !== "https:" || el.username || el.password ||
                        el.hasAttribute("ping") || el.hasAttribute("attributionsrc") ||
                        (!el.target && doc.querySelector("base[target]")))) return false;
                    if (stamp(token) !== expected || (interactive && Date.now() >= expiry)) return !interactive;
                    if (!navigator.userActivation || navigator.userActivation.isActive) return false;
                    el.click();
                    return true;
                },
                stop() { observer.disconnect(); }
            };
        };
        let page = null, generation = 0;
        const stop = () => {
            page?.stop();
            page = null;
        };
        const run = async () => {
            const current = ++generation;
            const channel = window.webkit.messageHandlers.vaporPhonePage;
            let id = "", value = "ready";
            try {
                for (;;) {
                    const command = await channel.postMessage({id, value});
                    if (current !== generation || !command) return;
                    id = command.id;
                    const {op, session} = command;
                    const interactive = \#(allowInteraction) && op === "interact";
                    value = "unsupported";
                    if (op === "stop") {
                        stop();
                        value = "stopped";
                    } else if ((op === "begin" || op === "watch" || interactive) && !page) {
                        page = bind(session, command.origin, op === "watch", interactive);
                        if (page) value = "ok";
                    } else if (op === "stamp" && page) {
                        value = page.stamp(session) ?? "unsupported";
                    } else if (op === "apply" && page) {
                        const {expected, x, y, scroll, expiry} = command;
                        if (page.apply(session, expected, x, y, scroll, expiry)) value = "ok";
                    }
                }
            } finally {
                if (current === generation) stop();
            }
        };
        addEventListener("pagehide", () => { ++generation; stop(); });
        addEventListener("pageshow", e => { if (e.persisted) void run(); });
        void run();
    })();
    """#
}

extension NSWindow {
    var visibleFrameIntersectsScreen: Bool {
        guard let screen else { return false }
        let visible = frame.intersection(screen.visibleFrame)
        return visible.width >= 32 && visible.height >= 32
    }
}
#endif
