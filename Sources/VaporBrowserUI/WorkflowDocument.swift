// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

/// All recording and actuation live in a named isolated world on one main-frame document.
/// The page has no script message handler, approval callback or access to the recording.
@MainActor
public struct WorkflowDocument {
    private let view: WKWebView
    private let world: WKContentWorld
    private let session = UUID().uuidString

    public init(_ view: WKWebView) {
        self.view = view
        world = .world(name: "town.vapor.workflow")
    }

    @discardableResult
    private func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        var args = arguments
        args["session"] = session
        return try await view.callAsyncJavaScript(body, arguments: args, in: nil, contentWorld: world)
    }

    public func begin(recording: Bool, expectedURL: String) async throws {
        _ = try await call(Self.install, ["recording": recording, "expectedURL": expectedURL])
    }

    public func finishRecording() async throws -> [WorkflowStep] {
        guard let json = try await call("return await globalThis.vaporWorkflow.finish(session)") as? String else {
            throw WorkflowProblem("The teaching document was replaced.")
        }
        let steps = try JSONDecoder().decode([WorkflowStep].self, from: Data(json.utf8))
        try steps.forEach { try $0.validate() }
        return steps
    }

    public func prepare(_ step: WorkflowStep) async throws -> String {
        let data = try JSONEncoder().encode(step)
        guard let descriptor = String(data: data, encoding: .utf8),
              let label = try await call("return await globalThis.vaporWorkflow.prepare(session, JSON.parse(descriptor))",
                                         ["descriptor": descriptor]) as? String,
              !label.isEmpty, LearnedWorkflow.displayableValue(label) else {
            throw WorkflowProblem("The control needs an unambiguous, printable label for approval.")
        }
        return label
    }

    public func armClick() async throws {
        _ = try await call("return globalThis.vaporWorkflow.armClick(session)")
    }

    public func didClick() async throws -> Bool {
        try await call("return globalThis.vaporWorkflow.didClick(session)") as? Bool == true
    }

    public func perform(value: String) async throws {
        _ = try await call("return globalThis.vaporWorkflow.perform(session, value)",
                           ["value": value])
    }

    public func verifyFill(_ value: String) async throws -> Bool {
        try await call("return globalThis.vaporWorkflow.verifyFill(session, value)", ["value": value]) as? Bool == true
    }

    public func stop() async {
        _ = try? await call("globalThis.vaporWorkflow?.stop(session)")
    }

    private static let install = #"""
    if (location.href !== expectedURL || !globalThis.crypto?.subtle)
        throw Error("Teaching and replay require the same secure document (HTTPS or localhost).");
    if (globalThis.vaporWorkflow) throw Error("This document already has a workflow session.");
    const doc = document, initialURL = location.href, steps = [], events = new AbortController();
    let invalid = false, pinned = null, lastFill = null, clicked = false;
    const check = token => {
        if (token !== session || document !== doc || location.href !== initialURL || invalid)
            throw Error("The document or demonstration changed. Start a new demonstration.");
        if (doc.querySelector('input[type="password"], input[autocomplete~="one-time-code" i], input[autocomplete*="cc-" i]'))
            throw Error("Credential or payment controls are present on this document.");
    };
    check(session);
    const validKey = s => typeof s === "string" && /^[A-Za-z0-9_.:-]{1,80}$/.test(s);
    const labelOf = el => (el.getAttribute("aria-label") || el.labels?.[0]?.textContent ||
        (el.tagName === "INPUT" && /^(button|submit)$/.test(el.type) ? el.value : "") ||
        (el.matches("a,button") ? el.textContent : "") || el.id || el.getAttribute("data-testid") || "").trim();
    const buttonSelector = 'button,a[href],input[type="button" i],input[type="submit" i]';
    const visibleLabel = el => (el.localName === "input" ? el.value : el.innerText || "").trim().replace(/\s+/g," ");
    const visible = el => el.getClientRects().length > 0 && getComputedStyle(el).visibility === "visible" &&
        (!el.checkVisibility || el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true}));
    function uniqueButton(el) {
        const label = visibleLabel(el);
        const controls = doc.querySelectorAll(buttonSelector);
        if (!label || label.length > 160 || controls.length > 2048 ||
            Array.from(controls).some(other => other !== el && visible(other) &&
                visibleLabel(other).normalize("NFKC").toLowerCase() === label.normalize("NFKC").toLowerCase()))
            throw Error("A guided click requires a unique visible button or link label.");
    }
    function describe(el, kind) {
        const tag = el.localName;
        const attribute = validKey(el.id) ? "id" : "data-testid";
        const key = el.getAttribute(attribute);
        if (!validKey(key) || el.matches(":disabled, [aria-disabled=true i]") ||
            el.closest("[inert],[hidden],[aria-hidden=true i]") || !visible(el))
            throw Error("The demonstrated control must be visible, enabled and have a stable id or data-testid.");
        if (kind === "fill") {
            if (!el.matches('textarea,input[type="text" i],input:not([type]),input[type="search" i]') || el.readOnly ||
                /password|passcode|secret|token|credit|card|otp|one.time|verification|cvc|cvv/i.test(
                  [key,el.name,el.autocomplete,labelOf(el)].join(" ")))
                throw Error("Only ordinary text or search fields are supported.");
        } else if (!el.matches('button,a[href],input[type="button" i],input[type="submit" i]')) {
            throw Error("This control cannot be recorded.");
        }
        if (el.matches("a") && (el.origin !== location.origin || el.hasAttribute("download") ||
            (el.target && el.target !== "_self"))) throw Error("Links must stay in this tab and origin.");
        const form = el.form;
        if (form && (new URL(el.getAttribute("formaction") || form.action, location.href).origin !== location.origin ||
            !["","_self"].includes(el.getAttribute("formtarget") || form.target))) throw Error("Form leaves this tab or origin.");
        const matches = doc.querySelectorAll("[" + attribute + '="' + key + '"]');
        if (matches.length !== 1 || matches[0] !== el) throw Error("The control identifier is ambiguous.");
        const label = kind === "click" ? visibleLabel(el) : labelOf(el);
        if (!label || label.length > 160) throw Error("The control needs a short, visible label.");
        const stamp = JSON.stringify([kind,tag,attribute,key,el.type,label,el.href, el.target, el.formAction, el.formTarget, form?.action, el.formMethod, form?.method, form?.target]);
        return {kind,tag,attribute,key,stamp,label};
    }
    const digest = async s => Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",
        new TextEncoder().encode(s))), b => b.toString(16).padStart(2,"0")).join("");
    function record(event) {
        if (!event.isTrusted) return;
        try {
            check(session);
            const el = event.target?.closest?.("input,textarea,button,a,select,[role=button],[contenteditable=true]");
            if (!el) throw Error("Unrecognized action");
            const fill = el.matches('textarea,input[type="text" i],input:not([type]),input[type="search" i]');
            if (event.type === "click" && fill) return;
            const row = describe(el,event.type === "input" ? "fill" : "click");
            if (row.kind === "fill" && steps.at(-1)?.stamp === row.stamp) return;
            if (steps.length >= 32) throw Error("Too many steps");
            steps.push(row);
        } catch { invalid = true; events.abort(); }
    }
    if (recording) {
        for (const type of ["click","input"]) doc.addEventListener(type,record,{capture:true,signal:events.signal});
        // An implicit Enter submission has no stable demonstrated button in some browsers.
        doc.addEventListener("keydown", e => {
            if (e.isTrusted && e.key === "Enter" && !e.target?.matches("button,a")) invalid = true;
        },{capture:true,signal:events.signal});
        window.addEventListener("blur", () => {
            if (doc.activeElement?.matches("iframe,frame")) invalid = true;
        },{signal:events.signal});
    }
    window.addEventListener("pagehide", () => {
        invalid = true;
        globalThis.vaporWorkflow?.stop(session);
    },{once:true,signal:events.signal});
    globalThis.vaporWorkflow = {
        async finish(token) {
            check(token); events.abort();
            if (!recording || !steps.length) throw Error("No supported actions were recorded.");
            return JSON.stringify(await Promise.all(steps.map(async ({kind,tag,attribute,key,stamp}) =>
                ({kind,tag,attribute,key,signature:await digest(stamp)}))));
        },
        async prepare(token, step) {
            check(token); pinned = null;
            if (recording || !["id","data-testid"].includes(step.attribute) || !validKey(step.key))
                throw Error("Invalid workflow control.");
            const el = doc.querySelector("[" + step.attribute + '="' + step.key + '"]');
            if (!el) throw Error("The demonstrated control is missing.");
            if (step.kind === "click") uniqueButton(el);
            const row = describe(el,step.kind);
            if (row.tag !== step.tag || await digest(row.stamp) !== step.signature)
                throw Error("The demonstrated control has changed. Teach it again.");
            check(token);
            pinned = {el,row};
            el.scrollIntoView({block:"nearest"});
            return row.label;
        },
        armClick(token) {
            check(token); clicked = false;
            const p = pinned; pinned = null;
            if (!p || p.row.kind !== "click" || !p.el.isConnected || describe(p.el,"click").stamp !== p.row.stamp)
                throw Error("The demonstrated control has changed.");
            uniqueButton(p.el);
            const observe = event => {
                if (!event.isTrusted) return;
                doc.removeEventListener("click", observe, true);
                try {
                    check(token);
                    clicked = event.composedPath().includes(p.el) && p.el.isConnected &&
                        describe(p.el,"click").stamp === p.row.stamp;
                } catch { clicked = false; }
            };
            doc.addEventListener("click", observe, {capture:true,signal:events.signal});
            return true;
        },
        didClick(token) { check(token); return clicked; },
        perform(token,value) {
            check(token);
            const p = pinned; pinned = null; lastFill = null;
            if (!p || !p.el.isConnected || describe(p.el,p.row.kind).stamp !== p.row.stamp)
                throw Error("The approved control changed before dispatch.");
            const r = p.el.getBoundingClientRect();
            const hit = doc.elementFromPoint(r.left+r.width/2,r.top+r.height/2);
            if (!hit || !p.el.contains(hit)) throw Error("The approved control is covered or off screen.");
            if (p.row.kind !== "fill" || typeof value !== "string") throw Error("Only text fields can be filled.");
            p.el.value = value;
            p.el.dispatchEvent(new Event("input",{bubbles:true}));
            p.el.dispatchEvent(new Event("change",{bubbles:true}));
            lastFill = p.el;
            return true;
        },
        verifyFill(token,value) { check(token); return !!lastFill?.isConnected && lastFill.value === value; },
        stop(token) {
            if (token === session) { events.abort(); pinned = null; lastFill = null; steps.length = 0; delete globalThis.vaporWorkflow; }
        }
    };
    return true;
    """#
}
