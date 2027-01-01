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
    private var refusal: (stop: CapabilityHTTPStop, through: UInt64)?
    private var matches: ((NetworkTapExchange) -> Bool)?
    private var collecting: ((NetworkTapExchange) -> Bool)?
    /// Responses kept by `collecting`, oldest first, within the tap's own limits.
    private(set) var collected: [NetworkTapExchange] = []
    /// Same-origin path prefixes whose 401 and 403 responses never stop the operation.
    var ignoredRefusalPaths: [String] = []

    /// Reconsider the initial page load when the operation declares its API
    /// endpoints. The same check then runs between every step and every scroll.
    func watch(
        _ matches: @escaping (NetworkTapExchange) -> Bool,
        collecting: ((NetworkTapExchange) -> Bool)? = nil
    ) {
        self.matches = matches
        self.collecting = collecting
        collected = []
        inspectedThrough = 0
    }

    func bind(origin: String, to tab: TabHandle) throws {
        if self.origin == nil { self.origin = origin }
        tab.networkTapReaders.add(self)
        try check(tab)
    }

    // WebKit can commit a navigation between a native check and delivery of the
    // script. Keep this guard inside the same script as the actual action.
    func scoped(_ script: String) throws -> String {
        guard let origin, !origin.isEmpty else { throw SiteCapabilityProblem("Verify the operation site first.") }
        let literal = String(decoding: try JSONEncoder().encode(origin), as: UTF8.self)
        return "if (location.origin !== \(literal)) throw new Error('The page changed.');\n" + script
    }

    func beforeAction(on tab: TabHandle, until deadline: ContinuousClock.Instant? = nil) async throws {
        try check(tab)
        if let nextAction, nextAction > .now {
            try await Task.sleep(until: min(nextAction, deadline ?? nextAction), clock: .continuous)
        }
        try check(tab)
        firstActionSequence = firstActionSequence ?? tab.networkTapNextSequence
        nextAction = .now + .milliseconds(500)
    }

    func beforeScroll(
        on tab: TabHandle, replacing previous: String?, until deadline: ContinuousClock.Instant
    ) async throws -> String {
        try await beforeAction(on: tab, until: deadline)
        let ticket = await WebKitNetworkTap.prepareScroll(in: tab.webView, replacing: previous, until: deadline)
        // Apply any refusal delivered while waiting, even on timeout.
        try check(tab)
        guard let ticket else { throw PendingSiteRequest() }
        nextAction = .now + .milliseconds(500)
        return ticket
    }

    func check(_ tab: TabHandle) throws {
        try Task.checkCancellation()
        if tab.hasActiveHandoff { throw SiteCapabilityProblem("Wait for the person to return the tab.") }
        if let origin, (try? LearnedWorkflow.origin(of: tab.webView.url)) != origin {
            throw SiteCapabilityProblem("The tab changed sites. Verify the page before continuing.")
        }
        try tab.delegate.checkMainFrameResponse()
        for item in tab.networkTapExchanges { inspect(item) }
        if let refusal {
            // A throttle can arrive before the operation declares its endpoints.
            // A reused tab must not return a response from before that refusal.
            self.refusal = nil
            tab.networkTapExchanges.removeAll { $0.sequence <= refusal.through }
            collected.removeAll { $0.sequence <= refusal.through }
            throw refusal.stop
        }
    }

    /// The tap also calls this on eviction. Keep the strongest stop and the
    /// latest rejected sequence even when the response body leaves the ring.
    func inspect(_ item: NetworkTapExchange) {
        guard item.sequence > inspectedThrough else { return }
        inspectedThrough = item.sequence
        if collecting?(item) == true { collect(item) }
        // WebKitNetworkTap admits same-site fetch and XHR responses only.
        // Respect explicit throttles even during initial load. For other status
        // codes ignore unrelated background traffic from before the operation.
        let relevant = matches?(item) == true || (firstActionSequence.map { item.sequence >= $0 } == true
            && (try? LearnedWorkflow.origin(of: URL(string: item.url))) == origin)
        guard relevant || item.status == 429 || item.retryAfterMs != nil,
              !ignoresRefusal(item),
              let stop = CapabilityHTTPStop.response(item) else { return }
        let strongest = refusal.flatMap { CapabilityHTTPStop.strongestStop([$0.stop, stop]) } ?? stop
        refusal = (strongest, item.sequence)
    }

    // A manifest can name a page service that refuses every request in this browser.
    // Its refusals never stop the read, unless they carry a delay or come from the read's own endpoints.
    private func ignoresRefusal(_ item: NetworkTapExchange) -> Bool {
        CapabilityRefusalPaths.ignores(
            status: item.status, retryAfterMs: item.retryAfterMs, url: item.url, operationOrigin: origin ?? "",
            matchesOperation: matches?(item) == true, prefixes: ignoredRefusalPaths
        )
    }

    // Keep the first responses: a list read needs its first page more than its last.
    // Stay within the batch a read projects, so the read never drops the first page.
    private func collect(_ item: NetworkTapExchange) {
        let bytes = collected.reduce(0) { $0 + $1.responseBody.utf8.count }
        guard collected.count < WebKitNetworkTap.maxRingEntries * 2,
              bytes + item.responseBody.utf8.count <= NetworkTapExchange.maxBatchBytes else { return }
        collected.append(item)
    }

    /// A single callback in the operation's isolated world spaces each request or
    /// click against native actions too. Keep the original error if the script
    /// catches the rejection or WebKit reports a generic JavaScript exception.
    @MainActor
    final class PageActions: NSObject, WKScriptMessageHandlerWithReply {
        let name = "vaporAction" + UUID().uuidString
        let world = WKContentWorld.world(name: WebKitCapabilityDriver.isolatedWorldName)
        private let tab: TabHandle
        private let traffic: CapabilityPageTraffic
        private var pending: Task<Void, Never>?
        private var closed = false
        private(set) var failure: (any Error)?

        init(_ tab: TabHandle, traffic: CapabilityPageTraffic) {
            self.tab = tab
            self.traffic = traffic
            super.init()
            tab.webView.configuration.userContentController.addScriptMessageHandler(self, contentWorld: world, name: name)
        }

        func close() {
            closed = true
            pending?.cancel()
            tab.webView.configuration.userContentController.removeScriptMessageHandler(forName: name, contentWorld: world)
        }

        func userContentController(
            _ controller: WKUserContentController, didReceive message: WKScriptMessage,
            replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
        ) {
            guard !closed, failure == nil, pending == nil, message.frameInfo.isMainFrame,
                  message.webView === tab.webView, message.name == name else {
                replyHandler(nil, "The page action is unavailable.")
                return
            }
            pending = Task { @MainActor in
                defer { self.pending = nil }
                do {
                    try await self.traffic.beforeAction(on: self.tab)
                    try Task.checkCancellation()
                    replyHandler(true, nil)
                } catch {
                    self.failure = error
                    replyHandler(nil, "The page action stopped.")
                }
            }
        }
    }

    /// Isolated-world scripts do not pass through the page's passive tap.
    /// Queue their fetch calls, including Promise.all, and keep the status
    /// outside the script so a catch clause cannot report a successful read.
    static func guarded(_ script: String) throws -> String {
        let codes = String(decoding: try JSONEncoder().encode(CapabilityHTTPStop.providerCodes), as: UTF8.self)
        return #"""
        const send = globalThis.fetch.bind(globalThis);
        const beforePageAction = () => globalThis.webkit.messageHandlers[actionChannel].postMessage(null);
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
        let pending = Promise.resolve(), refusal = null;
        const queuedFetch = (...args) => {
          const current = pending.then(async () => {
            if (refusal) throw new Error('Provider paused requests.');
            await beforePageAction();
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
