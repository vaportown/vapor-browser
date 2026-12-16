// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import AppKit
import ImageIO
import VaporTabLink
import WebKit

@available(macOS 26, *)
struct PhonePicture: Equatable {
    let jpeg: Data
    let width: Int
    let height: Int
    let stamp: String
}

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

    init(view: WKWebView, document: PhonePageBridge, origin: String) {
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
        let token = session
        let installed = try await document.begin(view, key: token, origin: origin) {
            try self.check()
            guard token == self.session else { throw TabLinkError.expired }
        }
        try check()
        guard token == session, installed else { throw Failure.unsupported }
        bound = true
    }

    private func check() throws {
        guard !closed, !Task.isCancelled, !view.isLoading, !view.isHiddenOrHasHiddenAncestor,
              view.cameraCaptureState == .none, view.microphoneCaptureState == .none,
              view.window?.isVisible == true, view.window?.isMiniaturized == false,
              let window = view.window, window.attachedSheet == nil, window.screen != nil, window.alphaValue > 0,
              window.occlusionState.contains(.visible), window.visibleFrameIntersectsScreen,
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
                let data = try await Self.jpeg(image)
                if token != session { return nil }
                try check()
                return PhonePicture(jpeg: data, width: image.width, height: image.height, stamp: after)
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

    private nonisolated static func jpeg(_ image: CGImage) async throws -> Data {
        for quality in [0.78, 0.57, 0.36] {
            let data = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(encoder, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(encoder) else { break }
            if data.length <= 480 * 1024 { return data as Data }
        }
        throw TabLinkError.unavailable
    }

    func apply(_ command: TabCommand, to picture: PhonePicture) async throws {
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
        document.channel.stop(session)
    }

    // Only the isolated main frame waits for commands. It starts observing layout
    // after the Mac approves the origin and never reads text or field values.
    static let script = #"""
    (() => {
        if (location.protocol !== "https:") return;
        const bind = (session, origin) => {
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
                    location.origin !== origin || doc.visibilityState !== "visible" ||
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
                    if (Date.now() >= expiry || stamp(token) !== expected) return true;
                    if (scroll) {
                        if (!Number.isFinite(scroll) || Math.abs(scroll) > 1) return false;
                        scrollBy({top: scroll * innerHeight, behavior: 'instant'});
                        return true;
                    }
                    if (!(x >= 0 && x < 1 && y >= 0 && y < 1)) return false;
                    const hit = doc.elementFromPoint(x * innerWidth, y * innerHeight);
                    if (!hit || hit.closest('input,textarea,select,label,form,[contenteditable],dialog,video,audio')) return false;
                    const el = hit.closest('button,a[href],summary,[role="button"]');
                    if (!el) return true;
                    if (!(el instanceof HTMLElement) || el.shadowRoot || el.closest('[inert],[hidden],[aria-disabled=true]') ||
                        el.matches(':disabled,[download],[popovertarget],[form],[formaction]') ||
                        !el.checkVisibility({checkOpacity:true, checkVisibilityCSS:true})) return false;
                    if (el.localName === 'a' && (el.origin !== origin || (el.target && el.target !== '_self'))) return false;
                    if (stamp(token) !== expected) return true;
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
                    value = "unsupported";
                    if (op === "stop") {
                        stop();
                        value = "stopped";
                    } else if (op === "begin" && !page) {
                        page = bind(session, command.origin);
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

private extension NSWindow {
    var visibleFrameIntersectsScreen: Bool {
        guard let screen else { return false }
        let visible = frame.intersection(screen.visibleFrame)
        return visible.width >= 32 && visible.height >= 32
    }
}
#endif
