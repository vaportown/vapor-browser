// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import XCTest

/// An absent result releases the write fence. A delayed page or failed
/// connection can hide a write that the provider already accepted.
final class SocialWriteUncertaintyTests: XCTestCase {
    private typealias Fields = [String: JSONValue]
    private struct Probe {
        let id: String
        let dom: Fields
        let params: Fields
        let dispatch: JSONValue
        let expected: String

        init(_ id: String, _ dom: Fields, params: Fields = [:], dispatch: JSONValue = .null, expected: String = "unknown") {
            self.id = id + "@1"
            self.dom = dom
            self.params = params
            self.dispatch = dispatch
            self.expected = expected
        }
    }

    private func check(_ probes: [Probe]) throws {
        let cases: [(module: String, input: JSONValue)] = try probes.map { probe in
            let package = try XCTUnwrap(BuiltInCapabilities.all.first { $0.manifest.id.rawValue == probe.id })
            let fixture = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["status"] == .string("applied") })
            let params = fixture.params.merging(probe.params) { _, override in override }
            var observed = probe.dom
            if ["x.user.follow@1", "x.user.moderate@1"].contains(probe.id), observed["url"] == nil {
                observed["url"] = fixture.rawPayload["domReadback"]?["url"]
            }
            return (package.moduleSource, .object([
                "mode": .string("verify_readback"), "capability": .string(probe.id), "params": .object(params),
                "payload": .object(["domReadback": .object(observed), "dispatchResponse": probe.dispatch]),
            ]))
        }
        for (result, probe) in zip(try runTransformsConcurrently(cases), probes) {
            XCTAssertEqual(result["status"], .string(probe.expected), "\(probe.id) with \(probe.dom)")
            if probe.expected != "applied" {
                XCTAssertEqual(result["output"], .null, probe.id)
            }
        }
    }

    func testTransportFailuresAndDelayedStateKeepTheFence() throws {
        let stale: [(String, String, Fields)] = [
            ("x.post.create", "composerError", ["composerOpen": .bool(true)]),
            ("x.reply.create", "composerError", ["composerOpen": .bool(true)]),
            ("x.post.quote", "composerError", ["dialogOpen": .bool(true)]),
            ("x.thread.create", "composerError", ["modalStillOpen": .bool(true)]),
            ("x.post.delete", "errorText", ["tweetStillPresent": .bool(true)]),
            ("x.post.engage", "errorText", ["tweetFound": .bool(true), "liked": .bool(false)]),
            ("x.dm.send", "errorAlert", ["messageFound": .bool(false), "composerPresent": .bool(true)]),
            ("x.dm.request.respond", "errorAlert", ["xchatMounted": .bool(true), "promptStillPresent": .bool(true)]),
            ("x.user.follow", "errorAlert", ["currentState": .string("not_following")]),
            ("x.user.moderate", "errorAlert", ["isBlockedControl": .bool(false)]),
            ("bluesky.post.engage", "errorToast", [
                "urlMatchesTarget": .bool(true), "anchorFound": .bool(true), "repostActive": .bool(false),
            ]),
            ("bluesky.user.follow", "errorToast", ["urlMatchesTarget": .bool(true), "followBtnPresent": .bool(true)]),
        ]
        var probes: [Probe] = []
        for (id, field, state) in stale {
            let package = try XCTUnwrap(BuiltInCapabilities.all.first { $0.manifest.id.rawValue == id + "@1" })
            let applied = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["status"] == .string("applied") })
            var confirmed = try XCTUnwrap(applied.rawPayload["domReadback"]?.objectValue)
            probes.append(Probe(id, confirmed, expected: "applied"))
            probes.append(Probe(id, state))
            for error in ["Network error", "Request timed out", "Something went wrong."] {
                var delayed = state
                delayed[field] = .string(error)
                confirmed[field] = .string(error)
                probes.append(Probe(id, delayed))
                probes.append(Probe(id, confirmed))
            }
        }
        probes.append(Probe("x.post.create", [:], dispatch: .object(["validationError": .string("Request timed out")])))
        probes.append(Probe("x.dm.request.respond", [
            "xchatMounted": .bool(true), "promptStillPresent": .bool(true), "requestItemStillListed": .bool(true),
        ], params: ["action": .string("delete"), "actionMode": .string("delete")]))
        try check(probes)
    }

    func testOnlyUncontradictedRejectionsReleaseTheFence() throws {
        var probes: [Probe] = []
        for (id, field) in [
            ("x.post.create", "composerOpen"), ("x.post.quote", "dialogOpen"),
            ("x.reply.create", "composerOpen"), ("x.thread.create", "modalStillOpen"),
        ] {
            var duplicate: Fields = [field: .bool(true), "composerError": .string("Whoops! You already said that.")]
            probes.append(Probe(id, duplicate, expected: "absent"))
            let confirmation = id == "x.thread.create" ? "Your posts were sent" : "Your post was sent"
            duplicate["toastText"] = .string(confirmation + ".")
            probes.append(Probe(id, duplicate))
            duplicate["toastText"] = .string(confirmation + ", then reverted.")
            probes.append(Probe(id, duplicate))
        }
        probes.append(Probe("x.post.create", ["composerOpen": .bool(true),
            "composerError": .string("Duplicate status rejected by composer.")], expected: "absent"))
        let rejection: JSONValue = .object(["validationError": .string("Duplicate status rejected by composer.")])
        probes.append(Probe("x.post.create", [:], dispatch: rejection, expected: "absent"))
        probes.append(Probe("x.post.create", ["toastText": .string("Your post was sent.")], dispatch: rejection))
        let failed: Fields = ["errorAlert": .string("Message failed to send"), "composerPresent": .bool(true)]
        probes.append(Probe("x.dm.send", failed, expected: "absent"))
        var conflict = failed
        conflict["composerCleared"] = .bool(true)
        probes.append(Probe("x.dm.send", conflict))
        probes.append(Probe("x.dm.send", ["errorAlert": .string("Message failed to send. Retrying.")]))
        try check(probes)
    }

    func testProfileNoticesMustIdentifyTheRequestedActionAndTarget() throws {
        let target = "https://x.com/grace_hopper"
        var probes: [Probe] = []
        for (action, verb) in [("block", "Blocked"), ("unblock", "Unblocked"), ("mute", "Muted"), ("unmute", "Unmuted")] {
            func notice(_ text: String, _ expected: String = "unknown", url: String = target) -> Probe {
                Probe("x.user.moderate", ["url": .string(url), "toastText": .string(text)],
                      params: ["action": .string(action)], expected: expected)
            }
            probes += [
                notice(verb + " @elsewhere"), notice(verb + " @grace_hopper2"),
                notice("You were " + verb.lowercased() + " by @grace_hopper"),
                notice(verb + " @grace_hopper, then undone"), notice(verb + " @grace_hopper. Waiting for confirmation."),
                notice(verb + " @grace_hopper", url: "https://x.com/elsewhere"),
                notice(verb + " @grace_hopper", "applied"), notice("You " + verb.lowercased() + " @Grace_Hopper.", "applied"),
            ]
        }
        for notice in ["You followed @grace_hopper", "Followed @grace_hopper", "You did not unfollow @grace_hopper",
                       "Unfollowed @elsewhere", "Unfollowed @grace_hopper, then undone"] {
            probes.append(Probe("x.user.follow", [
                "url": .string(target), "toastText": .string(notice), "currentState": .string("not_following"),
            ], params: ["action": .string("unfollow")]))
        }
        probes.append(Probe("x.user.follow", [
            "url": .string(target), "toastText": .string("You followed @Grace_Hopper."), "currentState": .string("following"),
        ], expected: "applied"))
        probes.append(Probe("x.user.follow", [
            "url": .string("https://x.com/elsewhere"), "currentState": .string("following"),
        ]))
        probes.append(Probe("x.user.moderate", ["url": .null, "toastText": .string("Blocked @grace_hopper")]))
        probes.append(Probe("x.user.moderate", ["isMutedBanner": .bool(true)], params: ["action": .string("mute")]))
        probes.append(Probe("x.user.follow", ["url": .null, "currentState": .string("following")]))
        try check(probes)
    }

    func testReversalSignalsCannotConfirmTheRequestedChange() throws {
        let reverted: JSONValue = .string("Your post was sent, then reverted.")
        try check([
            Probe("x.post.create", ["composerOpen": .bool(false), "toastText": reverted]),
            Probe("x.reply.create", ["composerOpen": .bool(false), "toastText": reverted]),
            Probe("x.post.quote", ["dialogOpen": .bool(false), "toastText": reverted]),
            Probe("x.post.delete", ["tweetStillPresent": .bool(false), "toastText": .string("Your post was deleted, then restored.")]),
            Probe("x.user.moderate", ["isBlockedControl": .bool(true), "toastText": .string("Unblocked @grace_hopper")]),
            Probe("x.user.moderate", ["toastText": .string("@grace_hopper was not blocked")]),
            Probe("x.user.moderate", ["toastText": .string("@grace_hopper is no longer muted")],
                  params: ["action": .string("mute")]),
            Probe("x.user.moderate", ["isMutedBanner": .bool(true), "toastText": .string("Unmuted @grace_hopper")],
                  params: ["action": .string("mute")]),
            Probe("x.user.moderate", ["hasFollowButton": .bool(true), "toastText": .string("Blocked @grace_hopper")],
                  params: ["action": .string("unblock")]),
            Probe("x.user.follow", ["currentState": .string("following"),
                "toastText": .string("You are no longer following @grace_hopper")]),
            Probe("x.user.follow", ["currentState": .string("not_following"), "toastText": .string("Following @grace_hopper")],
                  params: ["action": .string("unfollow")]),
            Probe("x.post.engage", ["tweetFound": .bool(true), "liked": .bool(true), "errorText": .string("Network error")],
                  params: ["action": .string("unlike")]),
            Probe("bluesky.user.follow", ["urlMatchesTarget": .bool(true), "unfollowBtnPresent": .bool(true),
                "errorToast": .string("Request timed out")], params: ["action": .string("unfollow")]),
            Probe("bluesky.post.engage", ["urlMatchesTarget": .bool(true), "anchorFound": .bool(true),
                "repostActive": .bool(true), "errorToast": .string("Request timed out")], params: ["action": .string("unrepost")]),
        ])
    }
}
