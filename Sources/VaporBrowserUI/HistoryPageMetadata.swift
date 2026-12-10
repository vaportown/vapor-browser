// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import WebKit

/// Collect only publisher metadata from the top-level committed document. No asset is fetched.
@MainActor
public enum HistoryPageMetadata {
    public static func read(from webView: WKWebView, expectedURL: URL) async -> (title: String, fields: [String: String])? {
        guard BrowserHistoryPrivacy.location(expectedURL) != nil, webView.url == expectedURL else { return nil }
        let script = #"""
            if (location.href !== expected) return null;
            const names = new Set(allowed), result = {}, counts = Object.create(null);
            function add(key, value) {
                if (!value || !names.has(key)) return;
                const count = (counts[key] || 0) + 1;
                if (count > 8) return;
                counts[key] = count;
                result[count === 1 ? key : key+"#"+count] = value.slice(0,1024);
            }
            const tags = document.head?.getElementsByTagName("meta") || [];
            for (let i=0;i<Math.min(tags.length,256);i++) {
                const m=tags[i];
                add((m.getAttribute("property") || m.getAttribute("name") || "").toLowerCase(), m.content);
            }
            add("lang", document.documentElement.lang);
            add("canonical", document.head?.querySelector('link[rel~="canonical" i]')?.href);
            return {title: document.title.slice(0, 768), fields: result};
            """#
        let value = try? await webView.callAsyncJavaScript(
            script,
            arguments: [
                "expected": expectedURL.absoluteString, "allowed": BrowserHistoryPrivacy.metadataNames,
            ], in: nil, contentWorld: .world(name: "town.vapor.history"))
        guard webView.url == expectedURL else { return nil }
        guard let document = value as? [String: Any], let title = document["title"] as? String,
              let fields = document["fields"] as? [String: String] else {
            return nil
        }
        return (title, fields)
    }
}
