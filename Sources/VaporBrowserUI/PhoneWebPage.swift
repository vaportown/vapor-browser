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
    private let world = WKContentWorld.world(name: "town.vapor.browser.iphone")
    private var size: CGSize?
    private var scale: CGFloat?
    private var closed = false

    init(view: WKWebView, origin: String) {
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
        let installed = try await view.callAsyncJavaScript(
            Self.install, arguments: ["session": session, "origin": origin], in: nil, contentWorld: world)
        try check()
        guard token == session, installed as? Bool == true else { throw Failure.unsupported }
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
        let stamp = try await view.callAsyncJavaScript(
            "return globalThis.iphonePage?.stamp(session)", arguments: ["session": session], in: nil, contentWorld: world)
        try check()
        guard let value = stamp as? String else { throw Failure.unsupported }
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
        var args: [String: Any] = ["session": session, "expected": picture.stamp,
                                   "expiry": Date().addingTimeInterval(0.75).timeIntervalSince1970 * 1000]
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
            let ok = try await view.callAsyncJavaScript(
                "return globalThis.iphonePage?.apply(session, expected, x, y, scroll, expiry)",
                arguments: args, in: nil, contentWorld: world)
            if token != session || view.isLoading { return }
            try check()
            guard ok as? Bool == true else { throw Failure.unsupported }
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
        let view = view, world = world, session = session
        Task { @MainActor in
            _ = try? await view.callAsyncJavaScript(
                "globalThis.iphonePage?.stop(session)", arguments: ["session": session], in: nil, contentWorld: world)
        }
    }

    // The world records document replacement and layout changes without copying page
    // text or field values. A site receives ordinary, untrusted DOM clicks only.
    private static let install = #"""
    const doc = document;
    if (globalThis.iphonePage || location.origin !== origin || !doc.body ||
        !['text/html', 'application/xhtml+xml'].includes(doc.contentType)) return false;
    let address = location.href, version = 0, closed = false;
    const sensitive = [
        'input[type="password" i]', 'input[autocomplete~="one-time-code" i]',
        'input[autocomplete*="cc-" i]', 'input[autocomplete*="password" i]',
        'input[autocomplete~="username" i]', 'input[autocomplete~="webauthn" i]',
        'input[type="file" i]', 'iframe', 'frame', 'embed', 'object'
    ].join(',');
    const observer = new MutationObserver(() => { ++version });
    const stamp = token => {
        if (closed || token !== session || doc !== document ||
            location.origin !== origin || doc.visibilityState !== "visible" ||
            doc.querySelector(sensitive) || doc.fullscreenElement || doc.pictureInPictureElement) return null;
        if (address !== location.href) { address = location.href; ++version; }
        if (observer.takeRecords().length) ++version;
        return [session, version, innerWidth, innerHeight, scrollX, scrollY, devicePixelRatio].join('/');
    };
    if (stamp(session) === null) return false;
    observer.observe(doc, {subtree:true, attributes:true, characterData:true, childList:true});
    const leave = () => { closed = true; observer.disconnect(); delete globalThis.iphonePage; };
    addEventListener("pagehide", leave, {once:true});
    globalThis.iphonePage = {
        stamp,
        async apply(token, expected, x, y, scroll, expiry) {
            await new Promise(resolve => requestAnimationFrame(resolve));
            if (Date.now() > expiry || stamp(token) !== expected) return true;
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
        stop(token) {
            if (token !== session) return;
            removeEventListener("pagehide", leave);
            leave();
        }
    };
    return true;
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
