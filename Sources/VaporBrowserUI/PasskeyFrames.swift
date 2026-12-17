// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

/// Only a direct child with an explicit grant can request an assertion. WebKit's public
/// frame API gives us the caller's origin but neither its parent nor its container policy.
/// Bind the exact sender to the embedding element in a separate WebKit content world.
/// spec[impl view.browser.delegated-sign-in]
@MainActor
package final class PasskeyFrames {
    struct Grant: Equatable {
        let top: PasskeyOrigin
        let topDocument: String
        let childDocument: String
    }

    private static let world = WKContentWorld.world(name: "VaporBrowserPasskeyFrames")
    private var pending: (PasskeyOrigin, Policy)?
    private var page: (PasskeyOrigin, Policy)?
    private var children: [PasskeyOrigin: Bool] = [:]
    private var checks = 0

    func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world
        ))
    }

    package func reset() {
        pending = nil
        page = nil
        children.removeAll()
    }

    /// WKNavigationResponse does not identify a particular subframe. If any response from
    /// an origin forbids sign-in, deny the whole origin until the top document changes.
    package func observe(_ response: WKNavigationResponse) {
        if response.isForMainFrame { reset() }
        guard let http = response.response as? HTTPURLResponse,
              let url = http.url, let origin = PasskeyOrigin(url: url),
              (try? PasskeyRelyingParty.effectiveDomain(of: origin)) != nil else { return }
        let policy = Policy(response: http)
        if response.isForMainFrame {
            pending = (origin, policy)
        } else if page != nil, children.count < 128 || children[origin] != nil {
            children[origin] = (children[origin] ?? true) && policy.permits(origin, from: origin)
        }
    }

    package func commit() {
        page = pending
        pending = nil
        children.removeAll()
    }

    func verify(_ frame: WKFrameInfo, in view: WKWebView, origin: PasskeyOrigin) async -> Grant? {
        guard !Task.isCancelled, checks < 16, let (top, policy) = page, !frame.isMainFrame,
              frame.webView === view, view.url.flatMap(PasskeyOrigin.init(url:)) == top,
              origin.scheme == top.scheme, children[origin] == true, policy.permits(origin, from: top),
              frame.request.url.flatMap(PasskeyOrigin.init(url:)) == origin else { return nil }
        checks += 1
        defer { checks -= 1 }
        let nonce = UUID().uuidString
        let args = ["nonce": nonce, "requester": origin.serialized, "embedder": top.serialized]
        do {
            let parent = try await view.callAsyncJavaScript(
                "return globalThis.passkeyPrepare(nonce, requester, embedder)",
                arguments: args, in: nil, contentWorld: Self.world
            )
            guard let parent = parent as? String, !Task.isCancelled else { return nil }
            let child = try await view.callAsyncJavaScript(
                "return globalThis.passkeyIdentify(nonce, requester, embedder)",
                arguments: args, in: frame, contentWorld: Self.world
            )
            guard let child = child as? String, !Task.isCancelled else { return nil }
            let allowed = try await view.callAsyncJavaScript(
                "return await globalThis.passkeyCheck(nonce)",
                arguments: args, in: nil, contentWorld: Self.world
            )
            guard allowed as? Bool == true, !Task.isCancelled, page?.0 == top, children[origin] == true,
                  view.url.flatMap(PasskeyOrigin.init(url:)) == top else { return nil }
            return Grant(top: top, topDocument: parent, childDocument: child)
        } catch {
            // WebKit invalidates WKFrameInfo when its document goes away.
            return nil
        }
    }

    /// WebKit on macOS does not expose document.permissionsPolicy on every release.
    /// Accept only unambiguous grants. A header can narrow an iframe grant, never create one.
    struct Policy {
        private static let feature = "publickey-credentials-get"
        private let allow: String?

        init(response: HTTPURLResponse) {
            let legacy = response.value(forHTTPHeaderField: "Feature-Policy") ?? ""
            let policy = response.value(forHTTPHeaderField: "Permissions-Policy") ?? ""
            if !(200..<300).contains(response.statusCode) || legacy.lowercased().contains(Self.feature) {
                allow = "()"
                return
            }
            let rules = policy.split(separator: ",").filter { $0.lowercased().contains(Self.feature) }
            guard !rules.isEmpty else { allow = nil; return }
            let pair = rules[0].split(separator: "=", maxSplits: 1)
            guard rules.count == 1, pair.count == 2,
                  pair[0].trimmingCharacters(in: .whitespaces) == Self.feature else { allow = "()"; return }
            allow = pair[1].trimmingCharacters(in: .whitespaces)
        }

        func permits(_ child: PasskeyOrigin, from top: PasskeyOrigin) -> Bool {
            guard let allow, allow != "*" else { return true }
            guard allow.hasPrefix("("), allow.hasSuffix(")") else { return false }
            let sites = allow.dropFirst().dropLast().split(separator: " ")
            let includesSelf = sites.contains("self") || sites.contains("\"\(top.serialized)\"")
            return includesSelf && (top == child || sites.contains("\"\(child.serialized)\""))
        }
    }

    /// A one-use nonce passes from the actual WKFrameInfo to the top document. The
    /// isolated listener runs before page scripts and consumes only the expected message.
    /// No request options, credentials, or document identifiers pass through postMessage.
    private static let script = #"""
    (() => {
      if (!isSecureContext || self.origin === 'null' || location.origin !== self.origin ||
          !['https:', 'http:'].includes(location.protocol) || parent !== top) return;
      const docID = crypto.randomUUID();
      const feature = 'publickey-credentials-get';
      const permits = () => {
        const policy = document.permissionsPolicy || document.featurePolicy;
        return !policy || policy.allowsFeature(feature);
      };
      if (self !== top) {
        globalThis.passkeyIdentify = (nonce, requester, embedder) => {
          const ancestors = location.ancestorOrigins;
          if (self.origin !== requester || ancestors.length !== 1 || ancestors[0] !== embedder || !permits()) return null;
          top.postMessage(nonce, embedder);
          return docID;
        };
        return;
      }

      // An allow attribute added after navigation cannot grant access to a loaded frame.
      const changed = new WeakSet();
      new MutationObserver(records => {
        // A site can append a blank frame, grant permission and set src in one turn.
        // Walk backwards to check which src was in effect when permission changed.
        const sources = new WeakMap();
        for (let i = records.length - 1; i >= 0; --i) {
          const { target: frame, attributeName: name, oldValue } = records[i];
          if (!(frame instanceof HTMLIFrameElement)) continue;
          if (name === 'src') { sources.set(frame, oldValue); continue; }
          if (frame.getAttribute(name) === oldValue) continue;
          const source = sources.has(frame) ? sources.get(frame) : frame.getAttribute('src');
          if (name === 'allow' && !source && frame.contentDocument?.URL === 'about:blank') continue;
          changed.add(frame);
        }
      }).observe(document, {subtree:true, attributeOldValue:true,
        attributeFilter:['allow','sandbox','srcdoc','credentialless','src']});
      const delegated = (source, requester) => {
        for (const frame of document.querySelectorAll('iframe[allow][src]')) {
          if (frame.contentWindow !== source) continue;
          if (changed.has(frame) || frame.hasAttribute('sandbox') || frame.hasAttribute('srcdoc') ||
              frame.hasAttribute('credentialless') || !frame.getAttribute('src')?.trim()) return false;
          const url = new URL(frame.src);
          if (url.origin !== requester || url.username || url.password || !['https:', 'http:'].includes(url.protocol)) return false;
          const rules = frame.getAttribute('allow').split(';').map(s => s.trim().split(/\s+/))
            .filter(tokens => tokens[0].toLowerCase() === feature);
          if (rules.length !== 1 || rules[0][0] !== feature) return false;
          const list = rules[0].slice(1);
          return !list.includes("'none'") && (!list.length || list.includes("'src'") || list.includes('*') ||
            list.includes(requester) || (list.includes("'self'") && requester === self.origin));
        }
        return false;
      };
      const pending = new Map();
      globalThis.passkeyPrepare = (nonce, requester, embedder) => {
        if (self.origin !== embedder || pending.size >= 16 || !permits()) return null;
        let finish;
        const answer = new Promise(resolve => { finish = resolve; });
        const timer = setTimeout(() => { pending.delete(nonce); finish(false); }, 2000);
        pending.set(nonce, {requester, answer, finish, timer});
        return docID;
      };
      addEventListener('message', event => {
        if (!pending.size || !event.isTrusted) return;
        const match = pending.get(event.data);
        if (!match) return;
        event.stopImmediatePropagation();
        try { match.finish(event.origin === match.requester && delegated(event.source, event.origin)); }
        catch { match.finish(false); }
      }, true);
      globalThis.passkeyCheck = async nonce => {
        const match = pending.get(nonce);
        if (!match) return false;
        const result = await match.answer;
        clearTimeout(match.timer);
        pending.delete(nonce);
        return result;
      };
    })();
    """#
}
