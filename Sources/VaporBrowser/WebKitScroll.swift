// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

private struct ScrollJSEnvelope: Decodable {
    let ok: Bool
    let pending: Bool?
    let error: String?
    let result: ScrollResult?
}

extension WebKitEngine {
    /// Scrolls the window or a target container inside `request.tabId` while pumping scoped
    /// animation frames so virtualized feeds and data grids mount rows even when hidden offscreen.
    public func scroll(request: ScrollRequest) async throws -> ScrollResult {
        try await scroll(request: request, scope: nil, appearVisible: false)
    }

    func scroll(
        request: ScrollRequest, expectedOrigin: String, traffic: CapabilityPageTraffic, appearVisible: Bool = false
    ) async throws -> ScrollResult {
        try await scroll(request: request, scope: (expectedOrigin, traffic), appearVisible: appearVisible)
    }

    private func scroll(
        request: ScrollRequest, scope: (origin: String, traffic: CapabilityPageTraffic)?, appearVisible: Bool
    ) async throws -> ScrollResult {
        let req = try request.validated()
        return try await withBusyTab(tabId: req.tabId) { tab in
            // A page request can start between the native check and the scroll.
            // Recheck before moving, with one deadline across all preparations.
            let deadline = ContinuousClock.now + .seconds(5)
            var previous: String?
            let envelope: ScrollJSEnvelope
            while true {
                let ticket = try await scope?.traffic.beforeScroll(on: tab, replacing: previous, until: deadline)
                if ticket != nil, (try? self.requireTabHandle(tabId: req.tabId)) !== tab {
                    throw PendingSiteRequest()
                }
                let rawResult = try await tab.webView.callAsyncJavaScript(
                    Self.virtualizedScrollJS,
                    arguments: [
                        "tabId": req.tabId,
                        "expectedOrigin": scope?.origin ?? "",
                        "ticket": ticket ?? "",
                        "direction": req.direction,
                        "pages": req.pages,
                        "count": req.count,
                        "selector": req.selector ?? "",
                        "countSelector": req.countSelector ?? "",
                        "settleMs": req.settleMs,
                        "appearVisible": appearVisible,
                    ],
                    in: nil,
                    contentWorld: .page
                )
                guard let jsonString = rawResult as? String,
                      let reply = try? JSONDecoder().decode(ScrollJSEnvelope.self, from: Data(jsonString.utf8))
                else {
                    throw SiteCapabilityProblem("Unexpected JavaScript response from offscreen scroll step.")
                }
                guard reply.pending == true else {
                    envelope = reply
                    break
                }
                try scope?.traffic.check(tab)
                guard let ticket, req.count == 1 else { throw PendingSiteRequest() }
                previous = ticket
            }
            if !envelope.ok {
                throw SiteCapabilityProblem(envelope.error ?? "Scroll operation failed in tab '\(req.tabId)'.")
            }
            guard let result = envelope.result else {
                throw SiteCapabilityProblem("Missing scroll telemetry from tab '\(req.tabId)'.")
            }
            if result.stepsCompleted > 0 {
                self.bumpSnapshotEpochOnScroll(tabId: req.tabId)
            }
            return result
        }
    }

    private static let virtualizedScrollJS = """
    if (expectedOrigin && location.origin !== expectedOrigin) {
      return JSON.stringify({ok: false, error: 'The tab changed sites.'});
    }
    let containerEl = null;
    if (typeof selector === 'string' && selector.length > 0) {
      try {
        containerEl = document.querySelector(selector);
      } catch (_) {
        return JSON.stringify({ ok: false, error: "Invalid scroll selector '" + selector + "'." });
      }
      if (!containerEl) {
        return JSON.stringify({ ok: false, error: "Scroll selector '" + selector + "' did not match any element." });
      }
      // A selector can name a list whose scrolling box is inside it.
      // Take a scrolling box at least half the list's height, so a short carousel is skipped.
      if (containerEl.scrollHeight <= containerEl.clientHeight) {
        const walker = document.createTreeWalker(containerEl, NodeFilter.SHOW_ELEMENT);
        for (let seen = 0; seen < 2000 && walker.nextNode(); seen += 1) {
          const el = walker.currentNode;
          const style = getComputedStyle(el);
          // A box that scrolls one way computes overflow-x as auto too, so judge by size.
          if ((style.overflowY === 'auto' || style.overflowY === 'scroll') &&
              el.scrollHeight > el.clientHeight && el.clientHeight * 2 >= containerEl.clientHeight) {
            containerEl = el;
            break;
          }
        }
      }
    }
    if (typeof countSelector === 'string' && countSelector.length > 0) {
      try {
        document.querySelectorAll(countSelector);
      } catch (_) {
        return JSON.stringify({ ok: false, error: "Invalid countSelector '" + countSelector + "'." });
      }
    }

    const origRAF = window.requestAnimationFrame;
    const origCAF = window.cancelAnimationFrame;
    const pendingFrames = new Map();
    let nextSyntheticId = 900000000;
    const nowTimestamp = () => (typeof performance !== 'undefined' && typeof performance.now === 'function')
      ? performance.now()
      : Date.now();
    let lastNativeFrameAt = nowTimestamp();

    window.requestAnimationFrame = function(cb) {
      if (typeof cb !== 'function') {
        return 0;
      }
      let fired = false;
      const id = ++nextSyntheticId;
      const invoke = (ts) => {
        if (fired) return;
        fired = true;
        const entry = pendingFrames.get(id);
        if (entry) {
          pendingFrames.delete(id);
          if (entry.timerId !== null) clearTimeout(entry.timerId);
          if (entry.nativeId !== null && typeof origCAF === 'function') {
            try { origCAF.call(window, entry.nativeId); } catch (_) {}
          }
        }
        cb(ts);
      };
      let nativeId = null;
      const offscreenOrHidden = Boolean(
        document.hidden || (typeof document.hasFocus === 'function' && !document.hasFocus())
      );
      if (!offscreenOrHidden && typeof origRAF === 'function') {
        try {
          nativeId = origRAF.call(window, (ts) => {
            lastNativeFrameAt = nowTimestamp();
            invoke(ts);
          });
        } catch (_) {}
      }
      const frameStalled = (nowTimestamp() - lastNativeFrameAt) >= 24;
      const delayMs = (offscreenOrHidden || frameStalled || nativeId === null) ? 16 : 24;
      const timerId = setTimeout(() => invoke(nowTimestamp()), delayMs);
      pendingFrames.set(id, {
        nativeId,
        timerId,
        cancel: () => { fired = true; }
      });
      return id;
    };

    window.cancelAnimationFrame = function(handle) {
      const entry = pendingFrames.get(handle);
      if (entry) {
        entry.cancel();
        pendingFrames.delete(handle);
        if (entry.timerId !== null) clearTimeout(entry.timerId);
        if (entry.nativeId !== null && typeof origCAF === 'function') {
          try { origCAF.call(window, entry.nativeId); } catch (_) {}
        }
        return;
      }
      if (typeof origCAF === 'function') {
        try { return origCAF.call(window, handle); } catch (_) {}
      }
    };

    const readMetrics = () => {
      if (containerEl) {
        const innerHeight = containerEl.clientHeight > 0 ? containerEl.clientHeight : (window.innerHeight || 800);
        const scrollY = containerEl.scrollTop || 0;
        const scrollHeight = containerEl.scrollHeight || 0;
        const atBottom = (scrollY + innerHeight) >= Math.max(0, scrollHeight - 2);
        return { scrollY, scrollHeight, innerHeight, atBottom };
      }
      const root = document.scrollingElement || document.documentElement || document.body;
      const innerHeight = window.innerHeight || (root ? root.clientHeight : 0) || 800;
      const scrollY = (typeof window.scrollY === 'number')
        ? window.scrollY
        : (window.pageYOffset || (root ? root.scrollTop : 0) || 0);
      const docHeight = document.documentElement ? (document.documentElement.scrollHeight || 0) : 0;
      const bodyHeight = document.body ? (document.body.scrollHeight || 0) : 0;
      const scrollHeight = root
        ? Math.max(root.scrollHeight || 0, docHeight, bodyHeight)
        : Math.max(docHeight, bodyHeight);
      const atBottom = (scrollY + innerHeight) >= Math.max(0, scrollHeight - 2);
      return { scrollY, scrollHeight, innerHeight, atBottom };
    };

    // Some lists load more only while the page is visible. For the length of this
    // scroll, a hidden page reports itself visible, then the browser's value returns.
    const presentVisible = appearVisible === true && document.visibilityState === 'hidden' &&
      !Object.getOwnPropertyDescriptor(document, 'hidden') &&
      !Object.getOwnPropertyDescriptor(document, 'visibilityState');
    try {
      if (presentVisible) {
        Object.defineProperty(document, 'hidden', { configurable: true, get: () => false });
        Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => 'visible' });
      }
      const sign = direction === 'up' ? -1 : 1;
      let stepsCompleted = 0;
      let consecutiveBoundaryStalls = 0;

      for (let step = 0; step < count; step += 1) {
        const before = readMetrics();
        const delta = sign * Math.max(40, Math.round(before.innerHeight * pages));
        if (ticket && !window.__vaporNetTapInstalled?.consumeScroll?.(ticket)) {
          return JSON.stringify({ok: false, pending: true});
        }

        if (containerEl) {
          if (typeof containerEl.scrollBy === 'function') {
            try {
              containerEl.scrollBy({ top: delta, behavior: 'instant' });
            } catch (_) {
              containerEl.scrollTop += delta;
            }
          } else {
            containerEl.scrollTop += delta;
          }
          containerEl.dispatchEvent(new Event('scroll', { bubbles: true }));
        } else {
          window.scrollBy(0, delta);
          const target = document.scrollingElement || document.documentElement || document.body;
          if (target && target !== document && target !== document.documentElement) {
            target.dispatchEvent(new Event('scroll', { bubbles: true }));
          }
        }
        document.dispatchEvent(new Event('scroll', { bubbles: true }));
        window.dispatchEvent(new Event('scroll', { bubbles: true }));

        if (settleMs > 0) {
          await new Promise((resolve) => setTimeout(resolve, settleMs));
        } else {
          await new Promise((resolve) => setTimeout(resolve, 0));
        }

        stepsCompleted += 1;
        const after = readMetrics();
        const atBoundary = direction === 'up' ? (after.scrollY <= 0) : after.atBottom;
        const heightGrew = after.scrollHeight > before.scrollHeight;
        if (atBoundary) {
          consecutiveBoundaryStalls = heightGrew ? 1 : (consecutiveBoundaryStalls + 1);
        } else {
          consecutiveBoundaryStalls = 0;
        }
        if (consecutiveBoundaryStalls >= 2) {
          break;
        }
      }

      const finalMetrics = readMetrics();
      const mountedCount = (typeof countSelector === 'string' && countSelector.length > 0)
        ? document.querySelectorAll(countSelector).length
        : null;

      return JSON.stringify({
        ok: true,
        result: {
          tabId,
          stepsCompleted,
          scrollY: finalMetrics.scrollY,
          scrollHeight: finalMetrics.scrollHeight,
          innerHeight: finalMetrics.innerHeight,
          atBottom: finalMetrics.atBottom,
          mountedCount
        }
      });
    } finally {
      if (presentVisible) {
        delete document.hidden;
        delete document.visibilityState;
      }
      window.requestAnimationFrame = origRAF;
      window.cancelAnimationFrame = origCAF;
    }
    """
}
