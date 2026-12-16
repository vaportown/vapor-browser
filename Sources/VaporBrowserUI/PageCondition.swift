// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

/// Wake on DOM changes. Keep a native deadline and recheck the document for
/// navigation, throttled page timers, and selectors such as :checked.
@MainActor
package struct PageCondition {
    private enum Signal: Sendable {
        case check
        case response(Bool)
    }

    private static let world = WKContentWorld.world(name: "town.vapor.wait")
    private let script: String

    package init(selector: String?, text: String?) {
        script = """
        const matches = () => \(waitConditionJS(selector: selector, text: text))
        if (matches()) return true;
        if (globalThis[key]) return false;
        return await new Promise(resolve => {
            let timer, next = 0;
            const stop = () => finish(false);
            const finish = matched => {
                observer.disconnect();
                clearTimeout(timer);
                removeEventListener('pagehide', stop);
                delete globalThis[key];
                resolve(matched);
            };
            const check = () => {
                timer = undefined;
                if (matches()) finish(true);
                // Limit layout reads on pages that mutate continuously.
                next = performance.now() + 8;
            };
            const observer = new MutationObserver(() => {
                if (timer !== undefined) return;
                const delay = next - performance.now();
                if (delay > 0) timer = setTimeout(check, delay);
                else check();
            });
            globalThis[key] = stop;
            addEventListener('pagehide', stop);
            observer.observe(document, {subtree:true, childList:true, attributes:true, characterData:true});
        });
        """
    }

    // Leave time for one last WebKit reply, even at the 100 ms minimum.
    package static func nextCheck(after now: ContinuousClock.Instant,
                                  until deadline: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        let last = deadline - .milliseconds(20)
        return now < last ? min(now + .milliseconds(100), last) : nil
    }

    package func wait(in view: WKWebView, until deadline: ContinuousClock.Instant,
                      validate: () throws -> Void) async throws -> Bool {
        let key = UUID().uuidString
        let (signals, sender) = AsyncStream<Signal>.makeStream()
        let clock = ContinuousClock()
        let timer = Task {
            while let next = Self.nextCheck(after: clock.now, until: deadline) {
                try await clock.sleep(until: next)
                sender.yield(.check)
            }
            try await clock.sleep(until: deadline)
            sender.finish()
        }
        defer {
            timer.cancel()
            sender.finish()
            view.callAsyncJavaScript("globalThis[key]?.()", arguments: ["key": key],
                                     in: nil, in: Self.world, completionHandler: nil)
        }
        // Each wait installs one observer per document. A failed evaluation
        // during navigation retries on the next native tick.
        var inFlight = 0
        sender.yield(.check)
        for await signal in signals {
            try Task.checkCancellation()
            if case .response(let matched) = signal {
                inFlight -= 1
                if !matched { continue }
            }
            try validate()
            guard clock.now < deadline else { return false }
            if case .response(true) = signal { return true }
            // One call may be waiting on the observer. Allow at most one
            // fallback alongside it if the page stops answering.
            guard inFlight < 2 else { continue }
            inFlight += 1
            view.callAsyncJavaScript(script, arguments: ["key": key], in: nil, in: Self.world) { result in
                sender.yield(.response((try? result.get()) as? Bool == true))
            }
        }
        try Task.checkCancellation()
        try validate()
        return false
    }
}
