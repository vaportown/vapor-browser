// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import WebKit

/// React stores the component tree on page-world DOM wrappers. Inspect it
/// only at a person's request. The isolated picker owns identity and approval.
@MainActor
enum ReactElementContext {
    static func read(in page: WKWebView, selector: String) async -> BrowserReactContext? {
        let result = try? await page.callAsyncJavaScript(script, arguments: [
            "selector": selector, "maxFrames": BrowserReactContext.maxFrames,
            "limit": BrowserReactContext.maxDescription,
        ], in: nil, contentWorld: .page)
        guard let json = result as? String, json.utf8.count <= 512 else { return nil }
        return try? JSONDecoder().decode(BrowserReactContext.self, from: Data(json.utf8))
    }

    // Follow React's DOM instance key and Fiber.return, as in React DevTools.
    // Read data descriptors only. Never invoke a component, a lazy loader, or
    // a getter. Missing or minified names leave the DOM selection usable.
    private static let script = #"""
    const own = (object, key) => {
        if (object == null) return;
        const field = Object.getOwnPropertyDescriptor(object, key);
        if (field && Object.hasOwn(field, "value")) return field.value;
    };
    function component(type) {
        for (let i = 0; type && i < 4; i++) {
            if (typeof type !== "object" && typeof type !== "function") break;
            const name = own(type, "displayName") || own(type, "name");
            if (typeof name === "string" && name.length <= 48 && /^[A-Z][A-Za-z0-9_]+$/.test(name)) return name;
            type = own(type, "render") || own(type, "type");
        }
    }
    function locationOf(fiber) {
        const info = own(fiber, "_debugSource");
        const file = own(info, "fileName"), line = own(info, "lineNumber"), col = own(info, "columnNumber");
        if (typeof file === "string" && file.length <= 1024 && Number.isSafeInteger(line) && line > 0 && line < 10000000) {
            const base = file.split(/[\\/]/).pop();
            if (/^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.(?:[jt]sx?|[cm]js)$/.test(base))
                return base + ":" + line + (Number.isSafeInteger(col) && col > 0 && col < 10000000 ? ":" + col : "");
        }
        // React 19 can record the JSX creation site as an Error. Accept a
        // filename and position only, never the stack, host, directories, or query.
        const stack = own(own(fiber, "_debugStack"), "stack");
        if (typeof stack !== "string") return;
        for (const row of stack.slice(0, 4096).split("\n", 16)) {
            if (row.length > 1024 || /node_modules|react-dom|jsx-runtime|[?#]/.test(row)) continue;
            const match = /(?:^|[\\/@( ])([A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.(?:[jt]sx?|[cm]js):[1-9][0-9]{0,6}:[1-9][0-9]{0,6})\)?$/.exec(row);
            if (match) return match[1];
        }
    }
    const node = document.querySelector(selector);
    if (!node) return null;
    const keys = Object.getOwnPropertyNames(node).slice(0, 256)
        .filter(k => k.startsWith("__reactFiber$") || k.startsWith("__reactInternalInstance$"));
    if (keys.length !== 1) return null;
    let current = own(node, keys[0]);
    if (!current || own(current, "stateNode") !== node) return null;
    const components = [], seen = new Set();
    let source, length = "React · ".length;
    for (let n = 0; current && n < 64 && components.length < maxFrames; n++) {
        if (seen.has(current)) return null;
        seen.add(current);
        if (!components.length && !source) {
            const value = locationOf(current);
            if (value && value.length <= 64 && length + value.length + 3 + 48 <= limit) {
                source = value;
                length += source.length + 3;
            }
        }
        const name = component(own(current, "type")) || component(own(current, "elementType"));
        if (name && components[components.length - 1] !== name) {
            length += name.length + (components.length ? 3 : 0);
            if (length > limit) break;
            components.push(name);
        }
        current = own(current, "return");
    }
    return components.length ? JSON.stringify({components, source}) : null;
    """#
}
