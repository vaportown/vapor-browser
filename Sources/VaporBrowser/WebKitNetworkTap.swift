// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

/// Passive same-origin and same-site JSON response tap and read-only webpack GraphQL `queryId` inspector.
/// Never reads, stores, or transmits request headers, request bodies, credentials, or third-party payloads.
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

    /// Returns true iff `exchangeURL` is same-origin, same-site (`eTLD+1` via `PublicSuffixList`),
    /// or a sibling loopback endpoint (for local testing), without downgrading HTTPS to HTTP.
    nonisolated static func isSameSiteOrLoopback(pageURL: URL, exchangeURL: URL) -> Bool {
        SiteCapabilityOriginPolicy.isSameSiteOrLoopback(baseURL: pageURL, candidateURL: exchangeURL)
    }

    /// Scans recent captured GraphQL URLs first, then loaded webpack chunk globals without mutating page state,
    /// to locate a GraphQL `queryId` exported alongside `operationName`.
    static func discoverGraphQLQueryId(
        in webView: WKWebView,
        exchanges: [NetworkTapExchange] = [],
        operationName: String,
        bundleGlobals: [String] = []
    ) async -> String? {
        let trimmedOp = operationName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmedOp.utf8.count) else {
            return nil
        }

        // Fast path: extract `<queryId>` from a live captured `/graphql/<queryId>/<operationName>` URL.
        for exchange in exchanges.reversed() {
            guard let url = URL(string: exchange.url) else { continue }
            let comps = url.pathComponents
            if let opIdx = comps.lastIndex(of: trimmedOp), opIdx >= 2,
               comps[opIdx - 2].lowercased() == "graphql"
            {
                let candidate = comps[opIdx - 1]
                if (1...128).contains(candidate.utf8.count), Self.isSafeQueryIdentifier(candidate) {
                    return candidate
                }
            }
        }

        let safeGlobals = bundleGlobals
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { (1...128).contains($0.utf8.count) && Self.isSafeQueryIdentifier($0) }

        let rawResult: Any?
        do {
            rawResult = try await webView.callAsyncJavaScript(
                Self.discoverGraphQLQueryIdJS,
                arguments: [
                    "opName": trimmedOp,
                    "bundleGlobals": safeGlobals,
                ],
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
                  let owner, !owner.phoneHeld,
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
                  let pageURL = owner.webView.url,
                  WebKitNetworkTap.isSameSiteOrLoopback(pageURL: pageURL, exchangeURL: parsedURL)
            else {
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
                responseBody: responseBody,
                retryAfterMs: CapabilityHTTPStop.delay(body["retryAfter"] as? String)
            )
            owner.networkTapExchanges.append(exchange)
            if owner.networkTapExchanges.count > WebKitNetworkTap.maxRingEntries {
                let overflow = owner.networkTapExchanges.count - WebKitNetworkTap.maxRingEntries
                owner.networkTapExchanges.removeFirst(overflow)
            }
            var totalBytes = owner.networkTapExchanges.reduce(0) { $0 + $1.responseBody.utf8.count }
            while totalBytes > NetworkTapExchange.maxTotalBufferBytes && owner.networkTapExchanges.count > 1 {
                let dropped = owner.networkTapExchanges.removeFirst()
                totalBytes -= dropped.responseBody.utf8.count
            }
        }
    }

    /// A page can start a request before an operation begins. Wait for its
    /// response notice, even when the optional sample window has elapsed.
    /// A native deadline also bounds an unresponsive page or renderer.
    static func prepareScroll(
        in webView: WKWebView, replacing previous: String?, until deadline: ContinuousClock.Instant
    ) async -> String? {
        guard .now < deadline else { return nil }
        let ticket = UUID().uuidString
        let (replies, result) = AsyncStream<Bool>.makeStream()
        let timeout = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            result.finish()
        }
        defer { timeout.cancel(); result.finish() }
        webView.callAsyncJavaScript(
            "return await window.__vaporNetTapInstalled.prepareScroll(ticket, previous);",
            arguments: ["ticket": ticket, "previous": previous ?? ""], in: nil, in: .page
        ) { response in
            if case .success(let value) = response { result.yield(value as? Bool == true) }
            result.finish()
        }
        var iterator = replies.makeAsyncIterator()
        guard await iterator.next() == true, .now < deadline else { return nil }
        return ticket
    }

    // WebKit must finish the action's response notices before another
    // native step can run. Never expose the action itself to page code.
    static func trackingRequests(_ action: String) -> String {
        #"""
        const settled = window.__vaporNetTapInstalled();
        if (typeof settled !== 'function') throw new Error('Page traffic is unavailable.');
        try {
          return (() => {
            \#(action)
          })();
        } finally {
          if (!await settled()) throw new Error('A site request did not finish. Stopped before the next action.');
        }
        """#
    }

    private static let userScriptJS = """
    (() => {
      'use strict';
      if (window.__vaporNetTapInstalled) return;
      // Track requests started by one site-operation step. A click can
      // return before its fetch or XHR has reported a refusal. Only the
      // operation that opened a batch receives its completion function.
      let batch = null;
      // Initial fetch and XHR calls have no action batch. Keep just a
      // count and one waiter. Any new request invalidates a prepared scroll.
      let active = 0, onIdle = null, prepared = null, invalidated = null;
      const track = () => {
        ++active;
        if (prepared) invalidated = prepared;
        prepared = null;
        let done = false, finish;
        if (batch) {
          if (batch.length >= \(maxRingEntries)) batch.overflow = true;
          else batch.push(new Promise(resolve => { finish = resolve; }));
        }
        return () => {
          if (done) return;
          done = true;
          if (finish) finish(true);
          if (--active === 0 && onIdle) onIdle(true);
        };
      };
      const begin = () => {
        if (batch) throw new Error('A page action is already pending.');
        const requests = [];
        batch = requests;
        let timer;
        const deadline = new Promise(resolve => {
          timer = setTimeout(() => {
            if (batch === requests) batch = null;
            resolve(false);
          }, 5000);
        });
        return async () => {
          try {
            // Include requests queued by the event handler's microtasks.
            await Promise.resolve();
            for (let i = 0; i < requests.length; ++i) {
              if (requests.overflow || !await Promise.race([requests[i], deadline])) return false;
            }
            return batch === requests && !requests.overflow;
          } finally {
            clearTimeout(timer);
            if (batch === requests) batch = null;
          }
        };
      };
      Object.defineProperty(begin, 'prepareScroll', {value: (ticket, previous) => {
        if (onIdle || typeof ticket !== 'string' || ticket.length !== 36) return false;
        // Only this document can replace an unused ticket lost to new traffic.
        if (previous && previous !== invalidated) return false;
        invalidated = prepared = null;
        if (!active) { prepared = ticket; return true; }
        return new Promise(resolve => {
          const complete = ready => {
            if (onIdle !== complete) return;
            clearTimeout(timer);
            onIdle = null;
            if (ready) prepared = ticket;
            resolve(ready);
          };
          const timer = setTimeout(() => complete(false), 5000);
          onIdle = complete;
        });
      }});
      Object.defineProperty(begin, 'consumeScroll', {value: ticket => {
        if (active || !prepared || prepared !== ticket) return false;
        prepared = null;
        return true;
      }});
      Object.defineProperty(window, '__vaporNetTapInstalled', {
        value: begin, configurable: false, enumerable: false, writable: false
      });

      if (location.protocol !== 'http:' && location.protocol !== 'https:') {
        return;
      }

      const MAX_BODY_BYTES = 2097152;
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

      const isLoopbackHost = (h) => h === '127.0.0.1' || h === 'localhost' || h === '::1' || h === '[::1]';
      const isIPLiteralHost = (h) => {
        if (!h || h.includes(':') || h.startsWith('[')) return true;
        const parts = h.split('.');
        const last = parts[parts.length - 1] || '';
        return /^[0-9]+$/.test(last);
      };

      const isSameSiteCandidate = (parsed) => {
        if (!parsed || (parsed.protocol !== 'http:' && parsed.protocol !== 'https:')) {
          return false;
        }
        if (location.protocol === 'https:' && parsed.protocol !== 'https:') {
          return false;
        }
        if (parsed.origin === location.origin) {
          return true;
        }
        const a = (location.hostname || '').toLowerCase();
        const b = (parsed.hostname || '').toLowerCase();
        if (!a || !b) return false;
        const aLoop = isLoopbackHost(a);
        const bLoop = isLoopbackHost(b);
        if (aLoop || bLoop) {
          return aLoop && bLoop;
        }
        if (isIPLiteralHost(a) || isIPLiteralHost(b)) {
          return false;
        }
        const aParts = a.split('.').filter(Boolean);
        const bParts = b.split('.').filter(Boolean);
        if (aParts.length < 2 || bParts.length < 2) {
          return false;
        }
        return aParts[aParts.length - 1] === bParts[bParts.length - 1]
          && aParts[aParts.length - 2] === bParts[bParts.length - 2];
      };

      // Record a refusal even if the response is empty, HTML, or too large.
      // The page receives its response unchanged. Only the retry delay survives the handoff.
      const refused = (url, method, status, header) => {
        if (status !== 401 && status !== 403 && status !== 408 && status !== 429 &&
            !(status >= 500 && status < 600)) return false;
        const retryAfter = header() || '';
        postTap({url, method, status, mimeType: '', responseBody: 'null',
          retryAfter: retryAfter.length <= 80 ? retryAfter : ''});
        return true;
      };

      const resolveCandidateUrl = (input) => {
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
        if (!isSameSiteCandidate(parsed)) {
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
            targetHref = resolveCandidateUrl(args[0]);
            method = resolveMethod(args[0], args[1]);
          } catch (_) {}

          const promise = origFetch.apply(this, args);
          if (targetHref && promise && typeof promise.then === 'function') {
            const finish = track();
            const recorded = promise.then((res) => {
              try {
                if (!res || typeof res.clone !== 'function') return;
                let finalHref = targetHref;
                if (res.url) {
                  const parsedFinal = new URL(res.url, location.href);
                  if (!isSameSiteCandidate(parsedFinal)) return;
                  finalHref = parsedFinal.href;
                }
                if (refused(finalHref, method, res.status, () => res.headers?.get('retry-after'))) return;
                const rawCt = (res.headers && typeof res.headers.get === 'function')
                  ? (res.headers.get('content-type') || '')
                  : '';
                const ct = String(rawCt).toLowerCase();
                if (!ct.includes('json') && !ct.includes('javascript') && !ct.includes('graphql')) {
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
                return cloned.text().then((bodyText) => {
                  try {
                    const cleanText = normalizeJsonBody(bodyText);
                    if (!cleanText) return;
                    postTap({
                      url: finalHref,
                      method,
                      status,
                      mimeType: rawCt || 'application/json',
                      retryAfter: (res.headers?.get('retry-after') || '').slice(0, 81),
                      responseBody: cleanText
                    });
                  } catch (_) {}
                }).catch(() => {});
              } catch (_) {}
            }).catch(() => {});
            recorded.then(finish);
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
              const href = resolveCandidateUrl(url);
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
            let finish;
            try {
              const meta = xhrMeta.get(this);
              if (meta && meta.url && !meta.attached && typeof this.addEventListener === 'function') {
                meta.attached = true;
                finish = track();
                this.addEventListener('loadend', finish, {once: true});
                this.addEventListener('load', () => {
                  try {
                    const current = xhrMeta.get(this);
                    if (!current || !current.url) return;
                    const rt = this.responseType || '';
                    let finalHref = current.url;
                    if (this.responseURL) {
                      const parsedResp = new URL(this.responseURL, location.href);
                      if (!isSameSiteCandidate(parsedResp)) return;
                      finalHref = parsedResp.href;
                    } else {
                      const parsedReq = new URL(current.url, location.href);
                      if (!isSameSiteCandidate(parsedReq)) return;
                    }
                    if (refused(finalHref, current.method || 'GET', this.status, () => this.getResponseHeader('retry-after'))) return;
                    if (rt !== '' && rt !== 'text' && rt !== 'json') return;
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
                      retryAfter: (this.getResponseHeader('retry-after') || '').slice(0, 81),
                      responseBody: cleanText
                    });
                  } catch (_) {}
                });
              }
            } catch (_) {}
            try {
              return origSend.apply(this, args);
            } catch (error) {
              if (finish) finish();
              throw error;
            }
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
      let globalNames = Array.isArray(bundleGlobals) && bundleGlobals.length > 0
        ? bundleGlobals.filter((name) => typeof name === 'string' && name.length > 0)
        : Object.keys(window).filter((key) => /^webpackChunk/i.test(key));
      if (globalNames.length === 0 && Array.isArray(window.webpackChunk_twitter_responsive_web)) {
        globalNames = ['webpackChunk_twitter_responsive_web'];
      }

      for (let g = 0; g < globalNames.length && g < 16; g += 1) {
        let chunks = null;
        try { chunks = window[globalNames[g]]; } catch (_) { chunks = null; }
        if (!Array.isArray(chunks)) continue;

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
      }
      return null;
    } catch (_) {
      return null;
    }
    """
}
