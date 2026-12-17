// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import WebKit

/// Work only on the current top-level visit. Neither scrolling, search nor
/// opening History can issue a request to a site in the history database.
@MainActor
package enum HistorySiteIcon {
    package static func capture(in view: WKWebView, history: BrowserHistoryStore, session: HistorySession,
                                visitID: String, url: URL, current: () -> Bool) async {
        guard current(), view.url == url,
              let scope = HistoryIcon.Scope(url: url, source: session.source, profile: session.profile),
              (try? await history.reserveIcon(for: scope)) == true,
              current(), let icon = await read(from: view, expected: url),
              current(), view.url == url else { return }
        try? await history.saveIcon(icon, for: visitID, session: session, url: url)
    }

    static func read(from view: WKWebView, expected: URL) async -> HistoryIcon? {
        guard view.url == expected, BrowserHistoryPrivacy.location(expected) != nil else { return nil }
        let script = #"""
            if (location.href !== expected) return null;
            const links = document.head?.getElementsByTagName("link") || [];
            const cap = 131072;
            let icon;
            for (let i = 0; i < Math.min(links.length, 128); ++i) {
                const link = links[i];
                if (!/(^|\s)(apple-touch-)?icon(\s|$)/i.test(link.rel)) continue;
                if (link.href.length > cap) continue;
                if (/^data:image\/(?:png|webp|gif|jpeg|x-icon|svg\+xml)[;,]/i.test(link.href)) {
                    icon = link.href;
                    break;
                }
                if (!network || link.href.length > 1024) continue;
                let url;
                try { url = new URL(link.href); } catch { continue; }
                if (url.protocol === "https:" && url.origin === location.origin &&
                    !url.username && !url.password && !url.search && !url.hash &&
                    /\.(?:ico|png|webp|gif|jpe?g|svg)$/i.test(url.pathname)) {
                    icon = url.href;
                    break;
                }
            }
            if (!icon && (!network || location.protocol !== "https:")) return null;
            const controller = new AbortController();
            const extract = async () => {
                const res = await fetch(icon || location.origin + "/favicon.ico", {
                    mode: icon?.startsWith("data:") ? "cors" : "same-origin",
                    cache: "force-cache", credentials: "omit", redirect: "error",
                    referrerPolicy: "no-referrer", signal: controller.signal
                });
                const type = (res.headers.get("content-type") || "").split(";")[0];
                if (!res.ok || !/^image\//i.test(type) || +res.headers.get("content-length") > cap) {
                    controller.abort();
                    return null;
                }
                const reader = res.body.getReader(), chunks = [];
                let total = 0;
                while (true) {
                    const {value, done} = await reader.read();
                    if (done) break;
                    total += value.byteLength;
                    if (total > cap) { controller.abort(); return null; }
                    chunks.push(value);
                }
                const bitmap = await createImageBitmap(new Blob(chunks, {type}),
                    {resizeWidth: side, resizeHeight: side, resizeQuality: "high"});
                try {
                    if (controller.signal.aborted || location.href !== expected) return null;
                    const canvas = document.createElement("canvas");
                    canvas.width = canvas.height = side;
                    const ctx = canvas.getContext("2d");
                    ctx.drawImage(bitmap, 0, 0, side, side);
                    return btoa(String.fromCharCode(...ctx.getImageData(0, 0, side, side).data));
                } finally { bitmap.close(); }
            };
            let timer;
            const timeout = new Promise(resolve => {
                timer = setTimeout(() => { controller.abort(); resolve(null); }, 1800);
            });
            try { return await Promise.race([extract(), timeout]); }
            catch { return null; }
            finally { clearTimeout(timer); }
            """#
        let value = try? await view.callAsyncJavaScript(
            script, arguments: ["expected": expected.absoluteString, "side": HistoryIcon.side,
                                "network": view.configuration.websiteDataStore.isPersistent],
            in: nil, contentWorld: .world(name: "town.vapor.history"))
        guard view.url == expected, let encoded = value as? String, encoded.utf8.count <= 5500,
              let pixels = Data(base64Encoded: encoded) else { return nil }
        return HistoryIcon(rgba: pixels)
    }
}
