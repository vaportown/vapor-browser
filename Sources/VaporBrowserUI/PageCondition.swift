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

    private let world: WKContentWorld
    private let script: String
    private let arguments: [String: Any]

    package init(selector: String?, text: String?) {
        self.init(world: .world(name: "town.vapor.wait"), arguments: [:],
                  predicate: "return \(waitConditionJS(selector: selector, text: text))")
    }

    /// Use package-owned script bodies only. Bind locator values through WebKit.
    /// Pass observe to helpers that enter a shadow root outside the document tree.
    package init(world: WKContentWorld, arguments: [String: Any], setup: String = "", predicate: String) {
        self.world = world
        self.arguments = arguments
        script = """
        // Attaching a shadow root need not mutate the document. A native
        // recheck must subscribe the original observer to newly found roots.
        if (globalThis[key]) {
            globalThis[key].recheck();
            return false;
        }
        \(setup)
        const matches = observe => {
            \(predicate)
        };
        const roots = new Set([document]);
        if (matches(root => roots.add(root))) return true;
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
            const observe = root => observer.observe(root, {
                subtree:true, childList:true, attributes:true, characterData:true
            });
            const check = (native = false) => {
                clearTimeout(timer);
                timer = undefined;
                // Release detached roots when a component re-renders.
                observer.disconnect();
                observe(document);
                try {
                    if (matches(observe)) return finish(true);
                } catch (_) {
                    return finish(false);
                }
                // Observe the first change immediately, then limit layout reads.
                next = native ? 0 : performance.now() + 8;
            };
            const observer = new MutationObserver(() => {
                if (timer !== undefined) return;
                const delay = next - performance.now();
                if (delay > 0) timer = setTimeout(check, delay);
                else check();
            });
            globalThis[key] = {stop, recheck: () => check(true)};
            addEventListener('pagehide', stop);
            roots.forEach(observe);
            roots.clear();
        });
        """
    }

    // Leave time for one last WebKit reply, even for short action deadlines.
    package static func nextCheck(after now: ContinuousClock.Instant,
                                  until deadline: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        let last = deadline - .milliseconds(20)
        return now < last ? min(now + .milliseconds(100), last) : nil
    }

    package func wait(in view: WKWebView, until deadline: ContinuousClock.Instant,
                      validate: () throws -> Void) async throws -> Bool {
        let key = UUID().uuidString
        var inputs = arguments
        inputs["key"] = key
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
        var inFlight = 0
        defer {
            timer.cancel()
            sender.finish()
            // A resolved observer cleans itself up. Only a pending call can
            // have left one behind, including when a fallback found the match.
            if inFlight > 0 {
                view.callAsyncJavaScript("globalThis[key]?.stop()", arguments: ["key": key],
                                         in: nil, in: world, completionHandler: nil)
            }
        }
        // Each wait installs one observer per document. A failed evaluation
        // during navigation retries on the next native tick.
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
            view.callAsyncJavaScript(script, arguments: inputs, in: nil, in: world) { result in
                sender.yield(.response((try? result.get()) as? Bool == true))
            }
        }
        try Task.checkCancellation()
        try validate()
        return false
    }
}
