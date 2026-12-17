// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import XCTest
@testable import VaporBrowserCore

final class LinkedInWriteUncertaintyTests: XCTestCase {
    private typealias Fields = [String: JSONValue]
    private let post = BuiltInCapabilities.linkedInPostCreateV1
    private let repost = BuiltInCapabilities.linkedInPostRepostV1
    private let company = BuiltInCapabilities.linkedInCompanyPostCreateV1
    private let comment = BuiltInCapabilities.linkedInCommentCreateV1
    private let engage = BuiltInCapabilities.linkedInPostEngageV1
    private let delete = BuiltInCapabilities.linkedInPostDeleteV1
    private let send = BuiltInCapabilities.linkedInDmSendV1
    private let connect = BuiltInCapabilities.linkedInNetworkConnectV1
    private let respond = BuiltInCapabilities.linkedInNetworkInvitationRespondV1

    private func check(
        _ cases: [(CapabilityPackage, String?, Fields, String)],
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let inputs = try cases.map { package, action, dom, _ in
            let sample = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["status"] == .string("applied") })
            var params = sample.params
            if let action { params["action"] = .string(action) }
            var observed = dom
            if package.manifest.id == connect.manifest.id, observed["url"] == nil {
                observed["url"] = sample.rawPayload["domReadback"]?["url"]
            }
            return (module: package.moduleSource, input: JSONValue.object([
                "mode": .string("verify_readback"), "capability": .string(package.manifest.id.rawValue),
                "params": .object(params), "payload": .object(["domReadback": .object(observed)]),
            ]))
        }
        let results = try runTransformsConcurrently(inputs)
        for (result, (package, action, dom, expected)) in zip(results, cases) {
            let context = "\(package.manifest.id) \(action ?? "") \(dom)"
            XCTAssertEqual(result["status"], .string(expected), context, file: file, line: line)
            if expected != "applied" { XCTAssertEqual(result["output"], .null, context, file: file, line: line) }
        }
    }

    func testAnUnchangedPageAndATransientErrorDoNotProveRejection() throws {
        let retry = JSONValue.string("Something went wrong. Please try again.")
        let timeout = JSONValue.string("The request timed out. Check your connection.")
        let network = JSONValue.string("Temporary network error")
        let invitation: Fields = [
            "senderHandle": .string("grace-hopper"), "invitationId": .string("7500000000000000001"),
            "pageMatches": .bool(true), "cardGone": .bool(false), "errorAlert": network,
        ]
        var cases: [(CapabilityPackage, String?, Fields, String)] = [
            (post, nil, ["composerOpen": .bool(true), "successToast": .bool(false), "errorAlert": retry], "unknown"),
            (repost, nil, ["composerOpen": .bool(true), "errorAlert": timeout], "unknown"),
            (company, nil, ["modalClosed": .bool(false), "errorAlert": network], "unknown"),
            (comment, nil, ["pageMatchesUrn": .bool(true), "editorPresent": .bool(true),
                            "editorCleared": .bool(false), "snippetMatched": .bool(false), "errorAlert": retry], "unknown"),
            (delete, nil, ["postStillPresent": .bool(true), "deletedToast": .bool(false), "errorAlert": retry], "unknown"),
            (send, nil, ["composerPresent": .bool(true), "composerCleared": .bool(false),
                         "messageFound": .bool(true), "errorAlert": timeout], "unknown"),
            (respond, "accept", invitation, "unknown"),
            (respond, "ignore", invitation, "unknown"),
            (connect, "connect", ["toastText": network, "isPending": .bool(false)], "unknown"),
            (connect, "follow", ["errorAlert": retry, "isFollowing": .bool(false)], "unknown"),
            (connect, "unfollow", ["errorAlert": timeout, "isFollowButton": .bool(false)], "unknown"),
        ]
        for action in ["like", "unlike", "save", "unsave", "repost"] {
            cases.append((engage, action, [
                "focalFound": .bool(true), "pageMatchesUrn": .bool(true), "reactionFound": .bool(true),
                "isLiked": .bool(action == "unlike"), "hasSave": .bool(action == "save"),
                "hasUnsave": .bool(action == "unsave"), "errorAlert": network,
            ], "unknown"))
        }
        try check(cases)
    }

    func testOnlySpecificRejectionsWithoutConflictingSignalsCanReleaseTheWrite() throws {
        let limit = JSONValue.string("You've reached the weekly invitation limit")
        let rejected = JSONValue.string("Message could not be sent")
        try check([
            (send, nil, ["errorAlert": rejected, "composerPresent": .bool(true), "composerCleared": .bool(false)], "absent"),
            (send, nil, ["errorAlert": rejected, "composerPresent": .bool(true), "composerCleared": .bool(true)], "unknown"),
            (send, nil, ["errorAlert": .string("Message could not be sent. Connection timed out.")], "unknown"),
            (connect, "connect", ["toastText": limit, "isPending": .bool(false)], "absent"),
            (connect, "connect", ["toastText": limit, "isPending": .bool(true)], "unknown"),
            (connect, "connect", ["errorAlert": limit, "toastText": .string("Invitation sent")], "unknown"),
            (connect, "connect", ["errorAlert": limit, "toastText": .string("Network error")], "unknown"),
            (connect, "follow", ["errorAlert": limit], "unknown"),
            (connect, "connect", ["toastText": .string("Invitation sent. Confirmation timed out.")], "unknown"),
            (connect, "connect", ["toastText": .string("Invitation sent. Expand your network.")], "applied"),
            (respond, "accept", ["pageMatches": .bool(true), "invitationId": .string("7500000000000000001"),
                                 "senderHandle": .string("grace-hopper"), "cardGone": .bool(true),
                                 "toastText": .string("Request timed out")], "unknown"),
            (respond, "accept", ["pageMatches": .bool(true), "invitationId": .string("7500000000000000001"),
                                 "senderHandle": .string("grace-hopper"), "cardGone": .bool(true),
                                 "toastText": .string("Grace Hopper is now in your network.")], "applied"),
        ])
    }

    func testProfileNoticesRejectNegationReversalAndOtherTargets() throws {
        try check([
            (connect, "connect", ["toastText": .string("No invitation sent.")], "unknown"),
            (connect, "connect", ["toastText": .string("Invitation sent. Pending approval.")], "unknown"),
            (connect, "connect", ["toastText": .string("Invitation sent. Then withdrawn."), "isPending": .bool(true)], "unknown"),
            (connect, "connect", ["toastText": .string("Invitation sent to Ada.")], "unknown"),
            (connect, "connect", ["toastText": .string("Invitation sent to Grace Hopper.")], "applied"),
            (connect, "follow", ["toastText": .string("You are not following Ada.")], "unknown"),
            (connect, "follow", ["toastText": .string("You are not following Grace Hopper."), "isFollowing": .bool(true)], "unknown"),
            (connect, "follow", ["toastText": .string("You are following Ada.")], "unknown"),
            (connect, "follow", ["toastText": .string("You are following Grace Hopper.")], "applied"),
            (connect, "unfollow", ["toastText": .string("You have not unfollowed Ada.")], "unknown"),
            (connect, "unfollow", ["toastText": .string("You are no longer following Grace Hopper.")], "applied"),
            (connect, "unfollow", ["toastText": .string("You are following Grace Hopper."), "isFollowButton": .bool(true)], "unknown"),
            (connect, "follow", ["isFollowButton": .bool(true), "isFollowing": .bool(true)], "unknown"),
            (connect, "unfollow", ["isFollowButton": .bool(true), "isFollowing": .bool(true)], "unknown"),
            (connect, "connect", ["url": .string("https://www.linkedin.com/in/ada/"), "isPending": .bool(true)], "unknown"),
            (connect, "connect", ["url": .null, "isPending": .bool(true)], "unknown"),
        ])
    }

    func testConfirmedWritesAndLateConflictingErrorsRemainDistinct() throws {
        let packages = [post, repost, company, comment, engage, delete, send, connect, respond]
        for report in try SiteCapabilityStore.grade(packages: packages) {
            XCTAssertTrue(report.passed, "\(report.id) \(report.results)")
        }
        let conflicts = try packages.map { package in
            let sample = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["status"] == .string("applied") })
            var dom = try XCTUnwrap((sample.rawPayload["domReadback"] ?? sample.rawPayload["dom"])?.objectValue)
            dom["errorAlert"] = .string("Request timed out. Waiting for confirmation.")
            return (package, sample.params["action"]?.stringValue, dom, "unknown")
        }
        try check(conflicts)
    }

    func testGenericPostFailureStillBlocksAnotherWriteAfterRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func store() -> SiteCapabilityStore {
            SiteCapabilityStore(
                capabilitiesRootURL: directory.appendingPathComponent("capabilities"),
                historyStore: BrowserHistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite")),
                builtInPackages: [post], pacing: .testing
            )
        }
        let origin = "https://www.linkedin.com"
        let driver = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin + "/feed/foryou/", signedOut: false, subject: "viewer", handle: "@ada"
        ))
        await driver.configureWriteFaults(throwOnWarmFetch: false, warmFetchStatus: 200, readbackDomValue: .object([
            "shareTriggerFound": .bool(true), "shareTriggerDisabled": .bool(false),
            "composerOpen": .bool(true), "successToast": .bool(false),
            "errorAlert": .string("Something went wrong. Please try again."),
        ]))
        func request(_ key: String) -> CapabilityPrepareRequest {
            CapabilityPrepareRequest(
                key: String(repeating: key, count: 64), capability: post.manifest.id,
                profile: "work", params: ["text": .string("Engineering update")]
            )
        }
        let first = store()
        let plan = try await first.prepare(request: request("a"), driver: driver)
        let result = try await first.confirm(request: CapabilityConfirmRequest(
            planId: try XCTUnwrap(plan.planId), approve: true, promptInWindow: false
        ), driver: driver)
        XCTAssertEqual(result.state, .unknown)
        let second = store()
        let replay = try await second.prepare(request: request("a"), driver: driver)
        XCTAssertEqual(replay, result)
        do {
            let retry = try await second.prepare(request: request("b"), driver: driver)
            _ = try await second.confirm(request: CapabilityConfirmRequest(
                planId: try XCTUnwrap(retry.planId), approve: true, promptInWindow: false
            ), driver: driver)
            XCTFail("A retry bypassed the pending post")
        } catch let error as SiteCapabilityProblem {
            XCTAssertTrue(error.localizedDescription.contains(try XCTUnwrap(plan.planId)))
        }
        let counters = await driver.counters()
        XCTAssertEqual(counters.uiMacroCalls, 1)
    }
}
