// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import WebKit

/// The window handles pointer events. WebKit only describes the visible
/// element at that point, in an isolated world with no page-facing bridge.
@MainActor
package struct ElementPickDocument {
    struct Hit: Decodable, Equatable {
        let element: BrowserPickedElement
        let x, y, width, height: Double

        func frame(in size: CGSize) -> CGRect {
            CGRect(x: x * size.width, y: y * size.height, width: width * size.width, height: height * size.height)
        }
    }

    private let view: WKWebView
    private let url: URL
    private let session = UUID().uuidString
    private static let world = WKContentWorld.world(name: "town.vapor.element-picker")

    init(_ view: WKWebView) throws {
        guard !view.isLoading, let url = view.url, SessionBrowserDocument.origin(url) != nil else {
            throw WorkflowProblem("Open a web page and wait for it to load before selecting an element.")
        }
        self.view = view
        self.url = url
    }

    func start() async throws {
        guard view.url == url, !view.isLoading else { throw Self.changed }
        _ = try await view.callAsyncJavaScript(Self.install, arguments: [
            "session": session, "tags": BrowserPickedElement.tags, "roles": BrowserPickedElement.roles,
            "labels": BrowserPickedElement.labels, "selectorLimit": BrowserPickedElement.selectorLimit,
            "depthLimit": BrowserPickedElement.depthLimit,
        ], in: nil, contentWorld: Self.world)
    }

    func sample(at point: CGPoint, pin: Bool = false) async throws -> Hit? {
        try await query(pin ? "pin" : "hover", at: point)
    }

    struct StaleSelection: Error {}

    /// The page can supply a hint but cannot select or confirm a node.
    func inspectReact(for hit: Hit) async throws -> BrowserReactContext? {
        guard try await query("review") == hit else { throw StaleSelection() }
        let context = await ReactElementContext.read(in: view, selector: hit.element.selector)
        guard try await query("review") == hit else { throw StaleSelection() }
        return context
    }

    func approved() async throws -> Hit? {
        try await query("approve")
    }

    /// The path alone cannot identify a node after a page re-renders.
    /// Ask the same isolated world that reviewed it, even after the picker closes.
    package static func stillSelected(_ element: BrowserPickedElement, in view: WKWebView) async -> Bool {
        guard !view.isLoading, let url = view.url else { return false }
        let value = try? await view.callAsyncJavaScript(
            "return globalThis.vaporSelectionMatches?.(selector, tag, role, label) === true",
            arguments: ["selector": element.selector, "tag": element.tag,
                        "role": element.role ?? "", "label": element.label ?? ""],
            in: nil, contentWorld: world
        )
        return value as? Bool == true && !view.isLoading && view.url == url
    }

    private static let changed = WorkflowProblem("The page changed. Select the element again.")

    private func query(_ action: String, at point: CGPoint = .zero) async throws -> Hit? {
        guard view.url == url, !view.isLoading else { throw Self.changed }
        let result = try await view.callAsyncJavaScript(
            "return globalThis.vaporPick(session, action, x, y)",
            arguments: ["session": session, "action": action, "x": point.x, "y": point.y],
            in: nil, contentWorld: Self.world
        )
        guard view.url == url, !view.isLoading else { throw Self.changed }
        guard let json = result as? String else { return nil }
        return try JSONDecoder().decode(Hit.self, from: Data(json.utf8))
    }

    func stop() {
        let token = session
        Task { @MainActor [weak view] in
            _ = try? await view?.callAsyncJavaScript(
                "globalThis.vaporPick?.(session, 'stop')",
                arguments: ["session": token], in: nil, contentWorld: Self.world
            )
        }
    }

    private static let install = #"""
    const doc = document, address = location.href;
    const names = new Set(tags), safeRoles = new Set(roles), captions = new Set(labels);
    const semantic = {
        a: "link", button: "button", img: "img", nav: "navigation", main: "main",
        h1: "heading", h2: "heading", h3: "heading", h4: "heading", h5: "heading", h6: "heading",
        article: "article", figure: "figure", dialog: "dialog", li: "listitem", ul: "list",
        ol: "list", table: "table", tr: "row", td: "cell"
    };
    function describe(node) {
        const path = [];
        for (let el = node; el !== doc.body; el = el.parentElement) {
            if (!el?.parentElement || path.length >= depthLimit - 1) return null;
            let part = names.has(el.localName) ? el.localName : "";
            if (!part || !el.matches(":only-of-type")) {
                const n = Array.prototype.indexOf.call(el.parentElement.children, el) + 1;
                if (n < 1 || n > 99999) return null;
                part += ":nth-child(" + n + ")";
            }
            path.push(part);
        }
        if (!path.length) return null;
        const selector = "body>" + path.reverse().join(">");
        if (selector.length > selectorLimit || doc.querySelector(selector) !== node) return null;
        const tag = names.has(node.localName) ? node.localName : "element";
        const role = semantic[tag] || (safeRoles.has(node.role) ? node.role : null);
        let label = null;
        // No form values, accessible names, attributes, or surrounding text.
        if ((tag === "button" || tag === "a") && node.childNodes.length === 1 &&
            node.firstChild.nodeType === Node.TEXT_NODE && node.firstChild.length <= 32) {
            const text = node.innerText?.trim();
            if (captions.has(text)) label = text;
        }
        return {tag, role, selector, label};
    }
    // Retain identity in this isolated world only. Checking a selector
    // without the original node could silently retarget a reordered list.
    function remember(node, element) {
        const selected = new WeakSet([node]);
        const changes = new MutationObserver(clear);
        function clear() {
            changes.disconnect();
            if (globalThis.vaporClearSelection !== clear) return;
            delete globalThis.vaporClearSelection;
            delete globalThis.vaporSelectionMatches;
        }
        changes.observe(node, {subtree:true, characterData:true, childList:true, attributes:true,
            attributeFilter:["role","aria-label","aria-labelledby","href","name","type","value","title"]});
        globalThis.vaporClearSelection = clear;
        globalThis.vaporSelectionMatches = (selector, tag, role, label) => {
            if (doc !== document || address !== location.href || doc.fullscreenElement ||
                selector !== element.selector || tag !== element.tag ||
                role !== (element.role ?? "") || label !== (element.label ?? "")) return false;
            const current = doc.querySelector(selector);
            if (!selected.has(current) || changes.takeRecords().length ||
                current.closest('input,textarea,select,option,iframe,frame,[contenteditable],[role="textbox"],[role="searchbox"],[hidden],[inert]') ||
                current.isContentEditable || JSON.stringify(describe(current)) !== JSON.stringify(element)) {
                clear();
                return false;
            }
            return true;
        };
    }
    globalThis.vaporStopPick?.();
    globalThis.vaporClearSelection?.();
    let pinned = null;
    const observer = new MutationObserver(() => { pinned = null; observer.disconnect(); });
    globalThis.vaporStopPick = () => {
        pinned = null;
        observer.disconnect();
        delete globalThis.vaporPick;
        delete globalThis.vaporStopPick;
    };
    globalThis.vaporPick = (token, action, x, y) => {
        if (token !== session) return null;
        if (action === "stop") { globalThis.vaporStopPick(); return null; }
        if (doc !== document || address !== location.href || doc.fullscreenElement)
            throw Error("The page changed.");
        if (action === "approve" || action === "review") {
            if (!pinned || observer.takeRecords().length) return null;
            ({x, y} = pinned);
        } else if (action === "pin") { pinned = null; observer.disconnect(); }
        if (!(x >= 0 && x < 1 && y >= 0 && y < 1)) return null;
        const hit = doc.elementFromPoint(x * innerWidth, y * innerHeight);
        if (!hit || hit.closest('input,textarea,select,option,iframe,frame,[contenteditable],[role="textbox"],[role="searchbox"]'))
            return null;
        const el = hit.closest('button,a[href],summary,[role="button"],[role="link"]') || hit.closest('svg') || hit;
        if (el.closest('[hidden],[inert]') || el.isContentEditable ||
            (el.checkVisibility && !el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true}))) return null;
        const element = describe(el);
        if (!element) return null;
        const r = el.getBoundingClientRect();
        const left = Math.max(0, r.left / innerWidth), top = Math.max(0, r.top / innerHeight);
        const width = Math.min(1, r.right / innerWidth) - left, height = Math.min(1, r.bottom / innerHeight) - top;
        if (!(width > 0 && height > 0)) return null;
        const json = JSON.stringify({element, x:left, y:top, width, height});
        if (action === "pin") {
            pinned = {x, y, el, json};
            observer.observe(el, {subtree:true, attributes:true, childList:true, characterData:true});
        }
        if (action === "approve" || action === "review") {
            if (pinned.el !== el || pinned.json !== json) return null;
            if (action === "approve") remember(el, element);
        }
        return json;
    };
    """#
}
