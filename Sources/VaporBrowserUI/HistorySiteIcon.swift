// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import WebKit

/// Work only on the current top-level visit. Neither scrolling, search nor
/// opening History can issue a request to a site in the history database.
@MainActor
package enum HistorySiteIcon {
    @discardableResult
    package static func capture(in view: WKWebView, history: BrowserHistoryStore, session: HistorySession,
                                visitID: String, url: URL, current: () -> Bool) async -> HistoryIcon? {
        guard current(), view.url == url,
              let scope = HistoryIcon.Scope(url: url, source: session.source, profile: session.profile) else { return nil }
        if (try? await history.reserveIcon(for: scope)) == true, current(),
           let icon = await read(from: view, expected: url), current(), view.url == url {
            try? await history.saveIcon(icon, for: visitID, session: session, url: url)
            return current() && view.url == url ? icon : nil
        }
        let stored = try? await history.cachedIcon(for: scope)
        return current() && view.url == url ? stored : nil
    }

    /// Try the page's declared icons in `HistoryIconCandidates` order, then
    /// the origin's `/favicon.ico`. Each loads as an ordinary image request,
    /// the kind a browser sends for any favicon, so a site sees no fetch or
    /// script signature. Another origin's icon is read only with CORS.
    /// WebKit decodes in the page's process.
    static func read(from view: WKWebView, expected: URL) async -> HistoryIcon? {
        guard view.url == expected, BrowserHistoryPrivacy.location(expected) != nil,
              let links = await links(in: view, expected: expected) else { return nil }
        let candidates = HistoryIconCandidates.ranked(links, page: expected,
                                                      network: view.configuration.websiteDataStore.isPersistent)
        guard !candidates.isEmpty else { return nil }
        return await load(candidates, in: view, expected: expected)
    }

    static func links(in view: WKWebView, expected: URL) async -> [HistoryIconCandidates.Link]? {
        guard view.url == expected else { return nil }
        let script = #"""
            if (location.href !== expected) return null;
            const links = document.head?.getElementsByTagName("link") || [];
            const found = [];
            for (let i = 0; i < Math.min(links.length, 128); ++i) {
                const link = links[i];
                if (!/icon/i.test(link.rel)) continue;
                found.push([link.rel, link.href, link.getAttribute("sizes") || "", link.type || ""]);
            }
            return found;
            """#
        let value = try? await view.callAsyncJavaScript(script, arguments: ["expected": expected.absoluteString],
                                                        in: nil, contentWorld: .world(name: "town.vapor.history"))
        guard view.url == expected, let rows = value as? [[String]] else { return nil }
        return rows.compactMap { $0.count == 4 ? HistoryIconCandidates.Link(rel: $0[0], href: $0[1], sizes: $0[2], type: $0[3]) : nil }
    }

    /// One second per candidate and three in all, so a stalled host can't
    /// starve the candidates after it.
    static func load(_ candidates: [HistoryIconCandidates.Candidate], in view: WKWebView, expected: URL,
                     perCandidate: Int = 1000, total: Int = 3000) async -> HistoryIcon? {
        guard view.url == expected else { return nil }
        let script = #"""
            if (location.href !== expected) return null;
            const settle = (promise, ms, cancel) => {
                let timer;
                const late = new Promise(resolve => { timer = setTimeout(() => { cancel?.(); resolve(null); }, ms); });
                return Promise.race([promise, late]).finally(() => clearTimeout(timer));
            };
            // Draw centred at 32 px. A cross-origin image without CORS taints
            // the canvas for good, so getImageData throws and each image
            // gets a fresh canvas.
            const draw = (image, width, height) => {
                if (!(width > 0 && height > 0) || width > 4096 || height > 4096) return null;
                const scale = side / Math.max(width, height);
                const w = Math.max(1, Math.round(width * scale)), h = Math.max(1, Math.round(height * scale));
                const canvas = document.createElement("canvas");
                canvas.width = canvas.height = side;
                const context = canvas.getContext("2d", {willReadFrequently: true});
                context.imageSmoothingQuality = "high";
                context.drawImage(image, (side - w) / 2, (side - h) / 2, w, h);
                const pixels = context.getImageData(0, 0, side, side).data;
                for (let i = 3; i < pixels.length; i += 4) {
                    if (pixels[i]) return btoa(String.fromCharCode(...pixels));
                }
                return null;
            };
            const decode = async (candidate, ms) => {
                // An embedded bitmap needs no request and no img-src permission.
                if (candidate.href.startsWith("data:") && !candidate.svg) {
                    const blob = await (await fetch(candidate.href)).blob();
                    const bitmap = await settle(createImageBitmap(blob), ms);
                    if (!bitmap) return null;
                    try { return draw(bitmap, bitmap.width, bitmap.height); } finally { bitmap.close(); }
                }
                const until = Date.now() + ms;
                const attempt = async anonymous => {
                    const image = new Image();
                    if (anonymous) image.crossOrigin = "anonymous";
                    const loaded = new Promise(resolve => {
                        image.onload = () => resolve(true);
                        image.onerror = () => resolve(false);
                    });
                    image.src = candidate.href;
                    if (!await settle(loaded, Math.max(0, until - Date.now()), () => { image.src = ""; })) return null;
                    // An SVG without an intrinsic size draws at the tile size.
                    return draw(image, image.naturalWidth || side, image.naturalHeight || side);
                };
                try { return await attempt(candidate.crossOrigin); }
                catch (error) {
                    // The site's own address redirected to another host, as
                    // Stripe's /favicon.ico does. Ask again with CORS.
                    if (candidate.crossOrigin || error?.name !== "SecurityError" || Date.now() >= until) return null;
                    return await attempt(true);
                }
            };
            const started = Date.now();
            for (const candidate of candidates) {
                const left = total - (Date.now() - started);
                if (left <= 0 || location.href !== expected) return null;
                try {
                    const encoded = await settle(decode(candidate, Math.min(perCandidate, left)), Math.min(perCandidate, left) + 50);
                    if (encoded && location.href === expected) return encoded;
                } catch {}
            }
            return null;
            """#
        let value = try? await view.callAsyncJavaScript(
            script, arguments: ["expected": expected.absoluteString, "side": HistoryIcon.side,
                                "perCandidate": perCandidate, "total": total,
                                "candidates": candidates.map { ["href": $0.href, "svg": $0.svg, "crossOrigin": $0.crossOrigin] }],
            in: nil, contentWorld: .world(name: "town.vapor.history"))
        guard view.url == expected, let encoded = value as? String, encoded.utf8.count <= 5500,
              let pixels = Data(base64Encoded: encoded) else { return nil }
        return HistoryIcon(rgba: pixels)
    }
}
