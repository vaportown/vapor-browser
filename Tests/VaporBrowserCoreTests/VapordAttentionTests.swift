// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

final class VapordAttentionTests: XCTestCase {
    private final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var requests: [URLRequest] = []
        var replies: [(Int, String)?]
        init(_ replies: [(Int, String)?]) { self.replies = replies }
        func send(_ request: URLRequest) -> (status: Int, body: Data)? {
            lock.withLock {
                requests.append(request)
                guard !replies.isEmpty, let reply = replies.removeFirst() else { return nil }
                return (reply.0, Data(reply.1.utf8))
            }
        }
    }

    private func client(_ recorder: Recorder) -> VapordAttention {
        VapordAttention(base: URL(string: "http://127.0.0.1:7845")!, token: "t") { recorder.send($0) }
    }

    private func answer(_ reply: VapordAttention.Reply) throws -> VapordAttention.Answer {
        guard case .answer(let answer) = reply else {
            XCTFail("expected an answer, got \(reply)")
            throw CancellationError()
        }
        return answer
    }

    // spec[verify person.attention.request]
    func testAsksForAWindowTurnWithTheTokenAndMapsTheAnswer() async throws {
        let recorder = Recorder([(200, #"{"id":"att_1","purpose":"window","state":"held","presentation":"behind","ahead":0,"presence":"on_call"}"#)])
        let reply = await client(recorder).ask(now: false, pid: 42)
        guard case .answer(let answer) = reply else { return XCTFail("\(reply)") }
        let request = try XCTUnwrap(recorder.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:7845/v2/attention")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["purpose"] as? String, "window")
        XCTAssertEqual(body["pid"] as? Int, 42)
        XCTAssertEqual(body["wait_secs"] as? Int, 0)
        XCTAssertNil(body["now"])
        XCTAssertEqual(PresentationDecision(vapord: answer), .showBehind("on call"))
    }

    // spec[verify person.attention.call]
    // spec[verify person.attention.watching]
    // spec[verify person.attention.away]
    func testEveryAnswerMapsToBrowsersDecisionOrFallsBack() {
        func answer(_ state: String, _ presentation: String? = nil, presence: String = "available", ahead: Int = 0) -> VapordAttention.Answer {
            VapordAttention.Answer(id: "att_1", state: state, presentation: presentation, ahead: ahead, presence: presence)
        }
        XCTAssertEqual(PresentationDecision(vapord: answer("held", "front")), .activate)
        XCTAssertEqual(PresentationDecision(vapord: answer("held", "no_focus", presence: "watching")), .showWithoutFocus("watching"))
        XCTAssertEqual(PresentationDecision(vapord: answer("waiting", presence: "away")), .waitForReturn("away"))
        XCTAssertEqual(PresentationDecision(vapord: answer("waiting", presence: "typing")), .waitForTypingPause("typing"))
        XCTAssertEqual(PresentationDecision(vapord: answer("waiting", presence: "typing", ahead: 2)), .waitForTurn("2 requests ahead"))
        XCTAssertEqual(PresentationDecision(vapord: answer("waiting", ahead: 1)), .waitForTurn("1 request ahead"))
        XCTAssertNil(PresentationDecision(vapord: answer("ended")))
        XCTAssertNil(PresentationDecision(vapord: answer("held", "sideways")))
        XCTAssertEqual(PresentationOutcome(.waitForTurn("1 request ahead"), presence: nil).mode, .waitingForTurn)
        XCTAssertTrue(PresentationOutcome(.waitForTurn("x"), presence: nil).isPending)
    }

    func testTellsAnOlderVapordFromAnUnreachableOneAndReleaseChecksTheId() async throws {
        let recorder = Recorder([nil, (404, #"{"error":"no such /v2 route"}"#), (200, "not json"), (429, "{}"),
                                 (200, #"{"id":"att_1","purpose":"window","state":"ended","ahead":0,"presence":"idle","ended":"expired"}"#)])
        let attention = client(recorder)
        var reply = await attention.ask()
        XCTAssertEqual(reply, .unreachable)
        reply = await attention.ask()
        XCTAssertEqual(reply, .notFound)
        reply = await attention.ask()
        XCTAssertEqual(reply, .unreachable)
        reply = await attention.ask()
        XCTAssertEqual(reply, .unreachable)
        reply = await attention.ask(id: "att_1")
        XCTAssertTrue(reply.ended)
        reply = await attention.release(id: "../../v2/notifications")
        XCTAssertEqual(reply, .notFound)
        reply = await attention.ask(id: "att_../x")
        XCTAssertEqual(reply, .notFound)
        XCTAssertEqual(recorder.requests.count, 5, "a bad id never reaches vapord")
    }

    func testAWriteReviewAsksForAnApprovalTurn() async throws {
        let recorder = Recorder([(200, #"{"id":"att_2","purpose":"approval","state":"waiting","ahead":1,"presence":"available"}"#)])
        let answer = try answer(await client(recorder).ask(purpose: "approval"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: recorder.requests.first?.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["purpose"] as? String, "approval")
        XCTAssertEqual(PresentationDecision(vapord: answer), .waitForTurn("1 request ahead"))
    }

    func testRenewalSendsOnlyTheIdAndTheHold() async throws {
        let recorder = Recorder([(200, #"{"id":"att_9","purpose":"window","state":"held","presentation":"front","presence":"idle"}"#)])
        _ = await client(recorder).ask(id: "att_9", now: true, pid: 7)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: recorder.requests.first?.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["id", "hold_secs", "wait_secs"])
        XCTAssertEqual(body["hold_secs"] as? Int, VapordAttention.holdSeconds)
        let capped = Recorder([(200, "{}"), (200, "{}")])
        _ = await client(capped).ask(id: "att_9", hold: 5_000)
        _ = await client(capped).ask(id: "att_9", hold: 0)
        let holds = capped.requests.compactMap {
            (try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any])?["hold_secs"] as? Int
        }
        XCTAssertEqual(holds, [600, 1], "vapord's limits")
    }

    func testLocalReadsTheTokenFromATemporaryHomeAndRefusesARemoteAddress() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertNil(VapordAttention.local(environment: [:], home: home), "no token, no vapord")
        let dir = home.appendingPathComponent(".local/share/vapor")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "secret\n".write(to: dir.appendingPathComponent("local-token"), atomically: true, encoding: .utf8)
        let local = try XCTUnwrap(VapordAttention.local(environment: [:], home: home))
        XCTAssertEqual(local.base.absoluteString, "http://127.0.0.1:7845")
        XCTAssertEqual(local.token, "secret")
        XCTAssertEqual(VapordAttention.local(environment: ["VAPOR_DAEMON_URL": "http://127.0.0.1:9000"], home: home)?.base.absoluteString,
                       "http://127.0.0.1:9000")
        XCTAssertNil(VapordAttention.local(environment: ["VAPOR_DAEMON_URL": "http://10.0.0.2:7845"], home: home))
        XCTAssertNil(VapordAttention.local(environment: ["VAPOR_DAEMON_URL": "https://127.0.0.1:7845"], home: home))
    }
}
