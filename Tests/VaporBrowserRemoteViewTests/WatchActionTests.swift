// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if VAPOR_WATCH_PRIVATE_LAB && VAPOR_PRIVATE_TAB_CONTROL && canImport(VaporWatchTransport)
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import JavaScriptCore
import XCTest
@testable import VaporBrowserUI
@testable import VaporTabLink
#if canImport(VaporWatchCodec)
import VaporWatchCodec
#endif

/// Synthetic replies to the real, one-request-at-a-time document channel.
/// Count only actions matching the current document stamp. This creates
/// no profile, window, web view or real input recipient.
// spec[ref view.remote.input-confined] spec[ref view.remote.biometric-presence+2]
@MainActor
private final class ActionDocument {
    let channel = PhoneDocumentChannel()
    let key = UUID().uuidString
    let origin = "https://fixture.invalid"
    var generation = 1
    var capture: (id: UUID, stamp: String)?
    var received = [[Double]]()
    var stopped = 0
    var stamp: String { "\(key)/\(generation)" }
    var commands = [String]()

    func reply(_ message: Any?, _ error: String?) {
        guard let m = message as? [String: Any], let id = m["id"] as? String, let op = m["op"] as? String else { return }
        commands.append(op)
        var value = "ok"
        if op == "apply" {
            if let x = m["x"] as? Double, let y = m["y"] as? Double, let dy = m["scroll"] as? Double,
               let deadline = m["expiry"] as? Double, deadline > Date().timeIntervalSince1970 * 1000,
               m["session"] as? String == key, m["expected"] as? String == stamp {
                received.append([x, y, dy])
            } else { value = "unsupported" }
        } else if op == "stamp" { value = stamp }
        else if op == "stop" { value = "stopped" }
        channel.receive(id: id, value: value, replyHandler: reply)
    }

    func open() async throws {
        channel.connected(reply)
        guard try await channel.beginInteraction(key: key, origin: origin, validate: {}) else {
            throw TabLinkError.unauthorized
        }
    }

    func wait(_ check: () -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(2)
        while !check() {
            guard .now < until else { throw TabLinkError.expired }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

@MainActor
extension WatchDocumentTests {
    /// Exercise the actual isolated document script in JavaScriptCore.
    /// The synthetic DOM has no WebKit page, network, profile or native event sink.
    func testIsolatedScriptChecksModeAndStampAtDispatch() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Private Browser lab requires macOS 26.") }
        for scenario in ["tap", "scroll", "watch", "expired", "mutated", "moved", "animated", "active",
                         "password", "form", "cross-site", "download", "other-document", "ping", "link",
                         "base", "popup", "credential", "protocol", "nan", "mixed", "string", "future"] {
            let context = try XCTUnwrap(JSContext())
            context.setObject(scenario, forKeyedSubscript: "scenario" as NSString)
            context.evaluateScript(#"""
            const window = globalThis, location = {protocol:"https:", origin: "https://fixture.invalid", href: "https://fixture.invalid/report"};
            const navigator = {userActivation: {isActive: scenario === "active"}};
            const innerWidth = 320, innerHeight = 192, scrollX = 0, scrollY = 0, devicePixelRatio = 1;
            let taps = 0, scrolled = 0, changed = false, result = 'pending', count = 0;
            function addEventListener() {}
            function scrollBy({top}) { scrolled += top }
            class MutationObserver {
                observe() {} disconnect() {}
                takeRecords() { return changed ? [{}] : [] }
            }
            class HTMLElement {
                localName = ["link","cross-site","ping","base","popup","credential","protocol"].includes(scenario)
                    ? "a" : "button";
                target = scenario === "popup" ? "_blank" : "";
                username = scenario === "credential" ? "other" : "";
                origin = scenario === "cross-site" ? "https://other.invalid" : location.origin;
                protocol = scenario === "protocol" ? "blob:" : "https:";
                matches() { return scenario === "download"; }
                hasAttribute(name) { return scenario === "ping" && name === "ping"; }
                closest(selector) {
                    if (selector.startsWith("input")) return scenario === "form" ? this : null;
                    return selector.startsWith("button") ? this : null;
                }
                checkVisibility() { return true; }
                click() { taps += 1; }
            }
            const document = {
                visibilityState: 'hidden', contentType: "text/html", body: {},
                querySelector(selector) {
                    if (selector === "base[target]") return scenario === "base" ? {} : null;
                    return scenario === "password" && count > 3 ? {} : null;
                },
                getAnimations() { return scenario === "animated" && count > 3 ? [{pending:true}] : []; },
                elementFromPoint() { return new HTMLElement(); }
            };
            window.webkit = {messageHandlers: {vaporPhonePage: {postMessage({value}) {
                const id = String(++count), session = "original";
                switch(count) {
                    case 1: return {id,session,op: scenario === "watch" ? "watch" : "interact",origin:location.origin};
                    case 2: if (value !== "ok") { result = "refused-open"; return null; }
                            return {id,session,op:"stamp"};
                    case 3:
                        changed = scenario === "mutated";
                        if (scenario === "moved") location.href += "#new";
                        if (scenario === "password" || scenario === "animated") count++;
                        return {id,session: scenario === "other-document" ? "other" : session,
                                op:"apply",expected:value,
                                x:scenario === "scroll" ? 0 : scenario === "string" ? "0.5" : 0.5,
                                y:scenario === "scroll" ? 0 : 0.25,
                                scroll:scenario === "nan" ? NaN : ["scroll","mixed"].includes(scenario) ? 0.5 : 0,
                                expiry:Date.now() + (scenario === "expired" ? -20 : scenario === "future" ? 5000 : 700)};
                    default: result=value; return null;
                }
            }}}};
            """#)
            XCTAssertNil(context.exception, scenario)
            context.evaluateScript(PhoneWebPage.script)
            XCTAssertNil(context.exception, scenario)
            let click = scenario == "tap" || scenario == "link"
            let permitted = click || scenario == "scroll"
            XCTAssertEqual(context.evaluateScript("result").toString(), permitted ? "ok" : "unsupported", scenario)
            XCTAssertEqual(context.evaluateScript("taps").toInt32(), click ? 1 : 0, scenario)
            XCTAssertEqual(context.evaluateScript("scrolled").toInt32(), scenario == "scroll" ? 96 : 0, scenario)
        }
    }


    func testTypedChannelRejectsArbitraryOperationsStaleStampsAndWatchOnlyInput() async throws {
        let doc = ActionDocument()
        let channel = doc.channel
        defer { channel.disconnect() }
        channel.connected(doc.reply)
        let opened = try await channel.begin(key: doc.key, origin: doc.origin, localWatch: true) {}
        XCTAssertTrue(opened)
        do {
            try await channel.act(.tap(x: 1, y: 1), key: doc.key, expected: doc.stamp, by: .now + .milliseconds(600))
            XCTFail("A read-only page accepted a tap.")
        } catch TabLinkError.unauthorized {}
        channel.stop(doc.key)
        try await doc.open()
        for op in ["begin", "watch", "interact", "apply", "other"] {
            do { _ = try await channel.call(op, key: doc.key); XCTFail("Generic page operation succeeded.") }
            catch TabLinkError.unauthorized {}
        }
        for action in [TabInteractionAction.tap(x: 10_000, y: 0), .scroll(vertical: -1001), .scroll(vertical: 0)] {
            do {
                try await channel.act(action, key: doc.key, expected: doc.stamp, by: .now + .milliseconds(600))
                XCTFail("Out-of-range action reached the document.")
            } catch TabLinkError.invalid {}
        }
        for limit in [ContinuousClock.now, .now + .seconds(5)] {
            do { try await channel.act(.scroll(vertical: 1), key: doc.key, expected: doc.stamp, by: limit)
                XCTFail("Invalid action deadline.")
            } catch TabLinkError.unauthorized {}
        }
        let old = doc.stamp
        doc.generation += 1
        do { try await channel.act(.scroll(vertical: 1), key: doc.key, expected: old, by: .now + .milliseconds(600))
            XCTFail("Discarded the page stamp.")
        } catch TabLinkError.expired {}
        XCTAssertEqual(doc.commands, ["watch", "stop", "interact", "apply"])
        XCTAssertTrue(doc.received.isEmpty)
    }

    func testSignedActionsUseOnlyTheCurrentFrameAndLocalDocument() async throws {
        let doc = ActionDocument()
        defer { doc.channel.disconnect() }
        try await doc.open()
        let owner = P256.Signing.PrivateKey(), person = P256.Signing.PrivateKey()
        let peer = try TabPeer(context: TabContext(ownerID: "owner", hostID: "home", hostDeviceID: "browser",
            deviceID: "receiver"), hostPublicKey: owner.publicKey.x963Representation,
            viewerPublicKey: person.publicKey.x963Representation)
        let handoff = UUID(), visit = UUID()
        let request = SHA256.hash(data: Data(("vapor.browser.request.v1:" + handoff.uuidString).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let selection = try BrowserWatchOffer.Selection(viewer: .init(peer: peer, device: .mac), visit: visit,
            handoff: handoff, document: UUID(), session: "s7", task: "task7", tab: "t7", profile: "fixture")
        let hold = BrowserWatchHold(selection: selection, origin: doc.origin, current: { true },
            stop: { doc.stopped += 1 }, read: {
                let stamp = try await doc.channel.call("stamp", key: doc.key)
                doc.capture = (UUID(), stamp)
                return try Self.patch(doc.received.count == 1)
            })
        defer { hold.invalidate() }
        let host = TabInteractionHost(takeTapAndScrollSigner: {
            { review in
                guard !Thread.isMainThread else { throw TabLinkError.invalid }
                return try owner.signature(for: review.statement).derRepresentation
            }
        }, current: { [weak hold] in hold?.valid() == true }, captureID: { doc.capture?.id },
        apply: { action, id, deadline in
            guard let capture = doc.capture, capture.id == id else { throw TabLinkError.expired }
            doc.capture = nil
            try await doc.channel.act(action, key: doc.key, expected: capture.stamp, by: deadline)
        })
        try hold.install(host)
        XCTAssertThrowsError(try hold.install(host))
        let viewer = TabInteractionViewer(current: { true }, confirmTapAndScroll: {
            try person.signature(for: $0.statement).derRepresentation
        })
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw TabLinkError.unavailable }
        let encoder = TabWatchEncoder()
        defer { encoder.close() }
        let serving = Task { [fd = pair[0]] in
            try await hold.serve(transferring: fd, peer: peer, visit: visit,
                sign: { try owner.signature(for: $0).derRepresentation }, live: { true }, encoder: encoder)
        }
        let opening = Task { [fd = pair[1]] in
            try await TabWatchClient.connect(transferring: fd, peer: peer, accountVisit: UUID(), visit: visit,
                owner: "owner", host: "home", session: "s7", task: "task7", createdAt: 7, tab: "t7", request: request,
                width: 320, height: 192, scale: 1, current: { true }, mode: .interactive(viewer)) {
                try person.signature(for: $0).derRepresentation
            }
        }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            opening.cancel()
            serving.cancel()
            hold.invalidate()
        }
        defer { deadline.cancel(); serving.cancel(); opening.cancel() }
        let session = try await opening.value
        defer { session.close() }
        try await serving.value
        XCTAssertThrowsError(try hold.install(host))
        var previous: TabWatchDisplay?
        for (index, action) in [TabInteractionAction.tap(x: 4250, y: 2750), .scroll(vertical: -250)].enumerated() {
            let display = try await next(session)
            try await doc.wait { viewer.canSend(for: display) }
            if let previous {
                do { try await viewer.send(.tap(x: 5, y: 3), for: previous); XCTFail("A replaced picture accepted input.") }
                catch TabLinkError.expired {}
            }
            try await viewer.send(action, for: display)
            try await doc.wait { doc.received.count == index + 1 }
            previous = display
        }
        let latest = try await next(session)
        try await doc.wait { viewer.canSend(for: latest) }
        doc.generation += 1
        try await viewer.send(.tap(x: 42, y: 7), for: latest)
        try await doc.wait { doc.stopped == 1 && !session.active }
        XCTAssertEqual(doc.received, [[0.425, 0.275, 0], [0, 0, -0.25]])
        XCTAssertFalse(viewer.canSend(for: latest))
        XCTAssertNil(session.reference)
    }
}
#endif
#endif
