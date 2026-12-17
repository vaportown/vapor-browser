// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

/// One driver owns one operation. It spaces actions inside the account permit,
/// including actions expanded from a list, and stops on a provider refusal.
@MainActor
final class CapabilityPageTraffic {
    private var nextAction: ContinuousClock.Instant?
    private var firstActionSequence: UInt64?
    private var origin: String?
    private var inspectedThrough: UInt64 = 0
    private var matches: ((NetworkTapExchange) -> Bool)?

    /// Reconsider the initial page load when the operation declares its API
    /// endpoints. The same check then runs between every step and every scroll.
    func watch(_ matches: @escaping (NetworkTapExchange) -> Bool) {
        self.matches = matches
        inspectedThrough = 0
    }

    func bind(origin: String, to tab: TabHandle) throws {
        if self.origin == nil { self.origin = origin }
        try check(tab)
    }

    // WebKit can commit a navigation between a native check and delivery of the
    // script. Keep this guard inside the same script as the actual action.
    func scoped(_ script: String) throws -> String {
        guard let origin, !origin.isEmpty else { throw SiteCapabilityProblem("Verify the operation site first.") }
        let literal = String(decoding: try JSONEncoder().encode(origin), as: UTF8.self)
        return "if (location.origin !== \(literal)) throw new Error('The page changed.');\n" + script
    }

    func beforeAction(on tab: TabHandle) async throws {
        try check(tab)
        if let nextAction, nextAction > .now {
            try await Task.sleep(until: nextAction, clock: .continuous)
        }
        try check(tab)
        firstActionSequence = firstActionSequence ?? tab.networkTapNextSequence
        nextAction = .now + .milliseconds(500)
    }

    func check(_ tab: TabHandle) throws {
        try Task.checkCancellation()
        if tab.hasActiveHandoff { throw SiteCapabilityProblem("Wait for the person to return the tab.") }
        if let origin, (try? LearnedWorkflow.origin(of: tab.webView.url)) != origin {
            throw SiteCapabilityProblem("The tab changed sites. Verify the page before continuing.")
        }
        try tab.delegate.checkMainFrameResponse()
        // WebKitNetworkTap admits same-site fetch and XHR responses only.
        // Respect explicit throttles even during initial load. For other status
        // codes ignore unrelated background traffic from before the operation.
        var refusals: [CapabilityHTTPStop] = []
        var rejected = Set<UInt64>()
        for item in tab.networkTapExchanges where item.sequence > inspectedThrough {
            inspectedThrough = item.sequence
            let relevant = matches?(item) == true || (firstActionSequence.map { item.sequence >= $0 } == true
                && (try? LearnedWorkflow.origin(of: URL(string: item.url))) == origin)
            guard relevant || item.status == 429 || item.retryAfterMs != nil,
                  let stop = CapabilityHTTPStop.response(item) else { continue }
            refusals.append(stop)
            rejected.insert(item.sequence)
        }
        if let stop = CapabilityHTTPStop.strongestStop(refusals), let last = rejected.max() {
            // Consume the refusal and stale results for this API. Keep other
            // endpoints' evidence for the next operation on a reused tab.
            tab.networkTapExchanges.removeAll {
                rejected.contains($0.sequence) || ($0.sequence <= last && matches?($0) == true)
            }
            throw stop
        }
    }

    /// Isolated-world scripts do not pass through the page's passive tap.
    /// Queue their fetch calls, including Promise.all, and keep the status
    /// outside the script so a catch clause cannot report a successful read.
    static func guarded(_ script: String) throws -> String {
        let codes = String(decoding: try JSONEncoder().encode(CapabilityHTTPStop.providerCodes), as: UTF8.self)
        return #"""
        const send = globalThis.fetch.bind(globalThis);
        const codes = \#(codes);
        const errorCode = value => {
          if (Number.isInteger(value) &&
              ([401, 403, 408, 429].includes(value) || (value >= 500 && value <= 599))) return value;
          if (typeof value !== 'string' || value.length > 64) return 0;
          const key = value.toLowerCase();
          return Object.prototype.hasOwnProperty.call(codes, key) ? codes[key] : 0;
        };
        const failure = item => errorCode(item?.extensions?.code) || errorCode(item?.code)
          || errorCode(item?.status) || errorCode(item);
        const applicationError = data => {
          if (Array.isArray(data?.errors)) {
            const statuses = data.errors.slice(0, 32).map(failure).filter(Boolean);
            if (statuses.length) return statuses.includes(429) ? 429 : statuses[0];
          }
          return failure(data?.error) ||
            ((data?.ok === false || data?.status === 'fail' || data?.status === 'error')
              ? failure(data) || errorCode(data?.message) : 0);
        };
        // Inspect a bounded copy. Leave the original stream and the bundled
        // script's deadline intact, including when the body stalls after headers.
        const inspect = async response => {
          if (!response.ok || !/json|graphql/i.test(response.headers.get('content-type') || '')) return 0;
          const limit = \#(NetworkTapExchange.maxBodyBytes);
          if (Number(response.headers.get('content-length')) > limit) return 0;
          const reader = response.clone().body?.getReader();
          if (!reader) return 0;
          const decoder = new TextDecoder();
          let text = '', size = 0;
          for (;;) {
            const {done, value} = await reader.read();
            if (done) break;
            size += value.length;
            if (size > limit) { reader.cancel().catch(() => {}); return 0; }
            text += decoder.decode(value, {stream: true});
          }
          try { return applicationError(JSON.parse(text + decoder.decode())); }
          catch (_) { return 0; }
        };
        let pending = Promise.resolve(), refusal = null, last = null;
        const queuedFetch = (...args) => {
          const current = pending.then(async () => {
            if (refusal) throw new Error('Provider paused requests.');
            if (last !== null) {
              const wait = last + 500 - performance.now();
              if (wait > 0) await new Promise(resolve => setTimeout(resolve, wait));
            }
            last = performance.now();
            const signal = args[1]?.signal || args[0]?.signal || AbortSignal.timeout(15_000);
            let response, status;
            try {
              response = await send(args[0], {...args[1], signal});
              status = errorCode(response.status) || await inspect(response);
            } catch (error) {
              if (signal.aborted) refusal = {status: 408};
              throw error;
            }
            if (status) {
              const field = response.headers.get('retry-after') || '';
              refusal = {status, retryAfter: field.length <= 80 ? field : ''};
              throw new Error('Provider paused requests.');
            }
            return response;
          });
          pending = current.then(() => {}, () => {});
          return current;
        };
        try {
          const value = await (async (fetch) => {
        \#(script)
          })(queuedFetch);
          await pending;
          return refusal || {value: value ?? null};
        } catch (error) {
          await pending;
          if (refusal) return refusal;
          throw error;
        }
        """#
    }
}
