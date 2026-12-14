// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

/// Passive same-origin JSON response tap and read-only webpack GraphQL `queryId` inspector.
/// Never reads, stores, or transmits request headers, request bodies, credentials, or cross-origin payloads.
@MainActor
enum WebKitNetworkTap {
    static let handlerName = "vaporNetTap"
    static let maxRingEntries = 32
    private static var isHookInstalled = false

    /// Registers the `.atDocumentStart` tap factory on `TabHandle` idempotently.
    static func installHook() {
        guard !isHookInstalled else { return }
        isHookInstalled = true
        TabHandle.makeNetworkTap = { controller in
            Attachment(installingIn: controller)
        }
    }

    /// Scans loaded `window.webpackChunk_twitter_responsive_web` modules without mutating page state
    /// to locate a GraphQL `queryId` exported alongside `operationName`.
    static func discoverGraphQLQueryId(in webView: WKWebView, operationName: String) async -> String? {
        let trimmedOp = operationName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmedOp.utf8.count) else {
            return nil
        }
        let rawResult: Any?
        do {
            rawResult = try await webView.callAsyncJavaScript(
                Self.discoverGraphQLQueryIdJS,
                arguments: ["opName": trimmedOp],
                in: nil,
                contentWorld: .page
            )
        } catch {
            return nil
        }
        guard let candidate = (rawResult as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...128).contains(candidate.utf8.count),
              Self.isSafeQueryIdentifier(candidate)
        else {
            return nil
        }
        return candidate
    }

    private static func isSafeQueryIdentifier(_ value: String) -> Bool {
        value.utf8.allSatisfy { byte in
            (65...90).contains(byte)
                || (97...122).contains(byte)
                || (48...57).contains(byte)
                || byte == 45
                || byte == 95
        }
    }

    @MainActor
    private final class Attachment: NSObject, TabNetworkTapAttachment, WKScriptMessageHandler {
        private weak var owner: TabHandle?

        init(installingIn controller: WKUserContentController) {
            super.init()
            let script = WKUserScript(
                source: WebKitNetworkTap.userScriptJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            controller.addUserScript(script)
            controller.add(self, name: WebKitNetworkTap.handlerName)
        }

        func bind(owner: TabHandle) {
            self.owner = owner
        }

        func uninstall(from controller: WKUserContentController) {
            controller.removeScriptMessageHandler(forName: WebKitNetworkTap.handlerName)
            owner = nil
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == WebKitNetworkTap.handlerName,
                  message.frameInfo.isMainFrame,
                  let owner,
                  let body = message.body as? [String: Any],
                  let url = body["url"] as? String,
                  !url.isEmpty,
                  let method = body["method"] as? String,
                  !method.isEmpty,
                  let responseBody = body["responseBody"] as? String,
                  !responseBody.isEmpty,
                  responseBody.utf8.count <= NetworkTapExchange.maxBodyBytes
            else {
                return
            }

            let status = (body["status"] as? NSNumber)?.intValue ?? (body["status"] as? Int) ?? 0
            let mimeType = (body["mimeType"] as? String) ?? "application/json"

            guard let parsedURL = URL(string: url),
                  let exchangeOrigin = try? LearnedWorkflow.origin(of: parsedURL)
            else {
                return
            }
            if let pageURL = owner.webView.url,
               let pageOrigin = try? LearnedWorkflow.origin(of: pageURL),
               pageOrigin != exchangeOrigin
            {
                return
            }

            let sequence = owner.networkTapNextSequence
            owner.networkTapNextSequence &+= 1
            let timestampMs = UInt64(max(0, Date().timeIntervalSince1970 * 1000))

            let exchange = NetworkTapExchange(
                sequence: sequence,
                timestampMs: timestampMs,
                url: url,
                method: method.uppercased(),
                status: status,
                mimeType: mimeType,
                responseBody: responseBody
            )
            owner.networkTapExchanges.append(exchange)
            if owner.networkTapExchanges.count > WebKitNetworkTap.maxRingEntries {
                let overflow = owner.networkTapExchanges.count - WebKitNetworkTap.maxRingEntries
                owner.networkTapExchanges.removeFirst(overflow)
            }
        }
    }

    private static let userScriptJS = """
    (() => {
      'use strict';
      if (window.__vaporNetTapInstalled) return;
      try {
        Object.defineProperty(window, '__vaporNetTapInstalled', {
          value: true,
          configurable: false,
          enumerable: false,
          writable: false
        });
      } catch (_) {
        window.__vaporNetTapInstalled = true;
      }

      if (location.protocol !== 'http:' && location.protocol !== 'https:') {
        return;
      }

      const MAX_BODY_BYTES = 524288;
      const utf8Encoder = typeof TextEncoder === 'function' ? new TextEncoder() : null;

      const postTap = (payload) => {
        try {
          const handler = window.webkit
            && window.webkit.messageHandlers
            && window.webkit.messageHandlers.vaporNetTap;
          if (handler && typeof handler.postMessage === 'function') {
            handler.postMessage(payload);
          }
        } catch (_) {}
      };

      const resolveSameOriginUrl = (input) => {
        if (location.protocol !== 'http:' && location.protocol !== 'https:') {
          return null;
        }
        let rawUrl = null;
        if (typeof input === 'string') {
          rawUrl = input;
        } else if (typeof URL === 'function' && input instanceof URL) {
          rawUrl = input.href;
        } else if (input && typeof input === 'object' && typeof input.url === 'string') {
          rawUrl = input.url;
        }
        if (!rawUrl) return null;
        const parsed = new URL(rawUrl, location.href);
        if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
          return null;
        }
        if (parsed.origin !== location.origin) {
          return null;
        }
        return parsed.href;
      };

      const resolveMethod = (input, init) => {
        if (init && typeof init.method === 'string' && init.method.length > 0) {
          return init.method.toUpperCase();
        }
        if (input && typeof input === 'object' && typeof input.method === 'string' && input.method.length > 0) {
          return input.method.toUpperCase();
        }
        return 'GET';
      };

      const normalizeJsonBody = (rawText) => {
        if (typeof rawText !== 'string' || rawText.length === 0 || rawText.length > MAX_BODY_BYTES) {
          return null;
        }
        let text = rawText;
        if (text.startsWith(")]}',")) {
          const newlineIndex = text.indexOf('\\n');
          text = newlineIndex >= 0 ? text.slice(newlineIndex + 1) : text.slice(5);
        } else if (text.startsWith(")]}'\\n")) {
          text = text.slice(5);
        }
        const trimmed = text.trim();
        if (trimmed.length === 0 || trimmed.length > MAX_BODY_BYTES) {
          return null;
        }
        const first = trimmed[0];
        if (first !== '{' && first !== '[') {
          return null;
        }
        if (utf8Encoder && utf8Encoder.encode(trimmed).length > MAX_BODY_BYTES) {
          return null;
        }
        return trimmed;
      };

      const origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = function(...args) {
          let targetHref = null;
          let method = 'GET';
          try {
            targetHref = resolveSameOriginUrl(args[0]);
            method = resolveMethod(args[0], args[1]);
          } catch (_) {}

          const promise = origFetch.apply(this, args);
          if (targetHref && promise && typeof promise.then === 'function') {
            promise.then((res) => {
              try {
                if (!res || typeof res.clone !== 'function') return;
                let finalHref = targetHref;
                if (res.url) {
                  const parsedFinal = new URL(res.url, location.href);
                  if (parsedFinal.origin !== location.origin) return;
                  finalHref = parsedFinal.href;
                }
                const rawCt = (res.headers && typeof res.headers.get === 'function')
                  ? (res.headers.get('content-type') || '')
                  : '';
                const ct = String(rawCt).toLowerCase();
                if (!ct.includes('json') && !ct.includes('javascript')) {
                  return;
                }
                const contentLength = (res.headers && typeof res.headers.get === 'function')
                  ? res.headers.get('content-length')
                  : null;
                if (contentLength && Number(contentLength) > MAX_BODY_BYTES) {
                  return;
                }
                const status = typeof res.status === 'number' ? res.status : 0;
                const cloned = res.clone();
                cloned.text().then((bodyText) => {
                  try {
                    const cleanText = normalizeJsonBody(bodyText);
                    if (!cleanText) return;
                    postTap({
                      url: finalHref,
                      method,
                      status,
                      mimeType: rawCt || 'application/json',
                      responseBody: cleanText
                    });
                  } catch (_) {}
                }).catch(() => {});
              } catch (_) {}
            }).catch(() => {});
          }
          return promise;
        };
      }

      if (typeof XMLHttpRequest === 'function' && XMLHttpRequest.prototype) {
        const xhrMeta = new WeakMap();
        const origOpen = XMLHttpRequest.prototype.open;
        const origSend = XMLHttpRequest.prototype.send;

        if (typeof origOpen === 'function' && typeof origSend === 'function') {
          XMLHttpRequest.prototype.open = function(method, url, ...rest) {
            try {
              const href = resolveSameOriginUrl(url);
              const verb = typeof method === 'string' && method.length > 0 ? method.toUpperCase() : 'GET';
              if (href) {
                xhrMeta.set(this, { url: href, method: verb, attached: false });
              } else {
                xhrMeta.delete(this);
              }
            } catch (_) {
              xhrMeta.delete(this);
            }
            return origOpen.call(this, method, url, ...rest);
          };

          XMLHttpRequest.prototype.send = function(...args) {
            try {
              const meta = xhrMeta.get(this);
              if (meta && meta.url && !meta.attached && typeof this.addEventListener === 'function') {
                meta.attached = true;
                this.addEventListener('load', () => {
                  try {
                    const current = xhrMeta.get(this);
                    if (!current || !current.url) return;
                    const rt = this.responseType || '';
                    if (rt !== '' && rt !== 'text' && rt !== 'json') return;
                    let finalHref = current.url;
                    if (this.responseURL) {
                      const parsedResp = new URL(this.responseURL, location.href);
                      if (parsedResp.origin !== location.origin) return;
                      finalHref = parsedResp.href;
                    } else {
                      const parsedReq = new URL(current.url, location.href);
                      if (parsedReq.origin !== location.origin) return;
                    }
                    const rawCt = (typeof this.getResponseHeader === 'function'
                      ? this.getResponseHeader('content-type')
                      : '') || '';
                    let rawBody = null;
                    if (rt === 'json') {
                      if (this.response !== null && this.response !== undefined) {
                        rawBody = JSON.stringify(this.response);
                      }
                    } else if (typeof this.responseText === 'string') {
                      rawBody = this.responseText;
                    }
                    const cleanText = normalizeJsonBody(rawBody);
                    if (!cleanText) return;
                    postTap({
                      url: finalHref,
                      method: current.method || 'GET',
                      status: typeof this.status === 'number' ? this.status : 0,
                      mimeType: rawCt || 'application/json',
                      responseBody: cleanText
                    });
                  } catch (_) {}
                });
              }
            } catch (_) {}
            return origSend.apply(this, args);
          };
        }
      }
    })();
    """

    private static let discoverGraphQLQueryIdJS = """
    try {
      const wanted = typeof opName === 'string' ? opName : '';
      if (!wanted) return null;

      const seen = new WeakSet();
      const findInObject = (node, depth) => {
        if (!node || typeof node !== 'object' || depth > 4) return null;
        if (seen.has(node)) return null;
        seen.add(node);
        if (node.operationName === wanted && typeof node.queryId === 'string' && node.queryId.length > 0) {
          return node.queryId;
        }
        const keys = Object.keys(node);
        for (let i = 0; i < keys.length && i < 64; i += 1) {
          let child = null;
          try { child = node[keys[i]]; } catch (_) { child = null; }
          const match = findInObject(child, depth + 1);
          if (match) return match;
        }
        return null;
      };

      const extractFromSource = (src) => {
        const forward = /queryId\\s*:\\s*["']([A-Za-z0-9_-]{1,128})["'][^}{]{0,400}?operationName\\s*:\\s*["']([^"']+)["']/g;
        let match = null;
        while ((match = forward.exec(src)) !== null) {
          if (match[2] === wanted) return match[1];
        }
        const reverse = /operationName\\s*:\\s*["']([^"']+)["'][^}{]{0,400}?queryId\\s*:\\s*["']([A-Za-z0-9_-]{1,128})["']/g;
        while ((match = reverse.exec(src)) !== null) {
          if (match[1] === wanted) return match[2];
        }
        return null;
      };

      const forbiddenGlobals = /\\b(window|document|globalThis|self|fetch|XMLHttpRequest|localStorage|sessionStorage|navigator|location|postMessage|indexedDB)\\b/;
      const chunks = window.webpackChunk_twitter_responsive_web;
      if (!Array.isArray(chunks)) return null;

      for (let c = 0; c < chunks.length; c += 1) {
        const entry = chunks[c];
        if (!entry || typeof entry !== 'object') continue;
        const modules = Array.isArray(entry) ? entry[1] : entry.modules;
        if (!modules || typeof modules !== 'object') continue;

        const modKeys = Object.keys(modules);
        for (let m = 0; m < modKeys.length; m += 1) {
          let modVal = null;
          try { modVal = modules[modKeys[m]]; } catch (_) { modVal = null; }
          if (!modVal) continue;

          if (typeof modVal === 'object') {
            const direct = findInObject(modVal, 0);
            if (direct) return direct;
            continue;
          }

          if (typeof modVal === 'function') {
            let src = '';
            try { src = Function.prototype.toString.call(modVal); } catch (_) { src = ''; }
            if (!src || !src.includes(wanted) || !src.includes('queryId')) continue;

            if (src.length <= 8192 && !forbiddenGlobals.test(src)) {
              try {
                const sandboxMod = { exports: {} };
                modVal(sandboxMod, sandboxMod.exports, () => ({}));
                const evaluated = findInObject(sandboxMod.exports, 0);
                if (evaluated) return evaluated;
              } catch (_) {}
            }

            const parsed = extractFromSource(src);
            if (parsed) return parsed;
          }
        }
      }
      return null;
    } catch (_) {
      return null;
    }
    """
}
