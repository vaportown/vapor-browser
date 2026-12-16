// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import XCTest

final class BuiltInCapabilitiesTests: XCTestCase {
    func testCatalogContainsValidatedStarterCapabilities() throws {
        let packages = BuiltInCapabilities.all
        XCTAssertEqual(packages.count, 85)

        let expectedIds = [
            "x.timeline.read@1",
            "x.thread.read@1",
            "x.bookmarks.read@1",
            "x.search.read@1",
            "x.profile.read@1",
            "x.notifications.read@1",
            "x.post.create@1",
            "x.reply.create@1",
            "x.post.quote@1",
            "x.post.engage@1",
            "x.post.delete@1",
            "x.dm.inbox.read@1",
            "x.dm.thread.read@1",
            "x.dm.send@1",
            "x.profile.relations.read@1",
            "x.user.follow@1",
            "x.user.moderate@1",
            "x.thread.create@1",
            "x.analytics.read@1",
            "x.lists.read@1",
            "x.list.timeline.read@1",
            "x.dm.request.respond@1",
            "linkedin.feed.read@1",
            "linkedin.post.read@1",
            "linkedin.profile.read@1",
            "linkedin.search.read@1",
            "linkedin.notifications.read@1",
            "linkedin.post.create@1",
            "linkedin.comment.create@1",
            "linkedin.post.repost@1",
            "linkedin.post.engage@1",
            "linkedin.post.delete@1",
            "linkedin.dm.inbox.read@1",
            "linkedin.dm.thread.read@1",
            "linkedin.dm.send@1",
            "linkedin.company.list@1",
            "linkedin.company.followers.read@1",
            "linkedin.company.invitable.read@1",
            "linkedin.company.invite_followers@1",
            "linkedin.company.post.create@1",
            "linkedin.network.connections.read@1",
            "linkedin.network.invitations.read@1",
            "linkedin.network.connect@1",
            "linkedin.network.invitation.respond@1",
            "linkedin.analytics.read@1",
            "linkedin.company.posts.read@1",
            "linkedin.saved.read@1",
            "bluesky.feed.read@1",
            "bluesky.post.read@1",
            "bluesky.profile.read@1",
            "bluesky.search.read@1",
            "bluesky.notifications.read@1",
            "bluesky.post.create@1",
            "bluesky.thread.create@1",
            "bluesky.post.engage@1",
            "bluesky.user.follow@1",
            "bluesky.post.delete@1",
            "reddit.feed.read@1",
            "reddit.post.read@1",
            "reddit.profile.read@1",
            "reddit.search.read@1",
            "reddit.notifications.read@1",
            "reddit.saved.read@1",
            "reddit.post.create@1",
            "reddit.comment.create@1",
            "reddit.post.engage@1",
            "reddit.user.follow@1",
            "substack.feed.read@1",
            "substack.saved.read@1",
            "substack.post.read@1",
            "substack.profile.read@1",
            "substack.search.read@1",
            "substack.notifications.read@1",
            "substack.notifications.unread@1",
            "substack.subscriptions.read@1",
            "substack.note.create@1",
            "substack.note.engage@1",
            "instagram.feed.read@1",
            "instagram.post.read@1",
            "instagram.profile.read@1",
            "threads.feed.read@1",
            "threads.post.read@1",
            "threads.profile.read@1",
            "ahrefs.keywords.overview@1",
            "gsc.performance.queries@1",
        ]
        XCTAssertEqual(packages.map(\.manifest.id.rawValue), expectedIds)

        let expectedAttachmentCaps: Set<String> = [
            "x.post.create@1",
            "x.reply.create@1",
            "x.post.quote@1",
            "x.dm.send@1",
            "linkedin.post.create@1",
            "linkedin.dm.send@1",
            "linkedin.company.post.create@1",
        ]

        for package in packages {
            XCTAssertEqual(package.source, .builtIn)
            XCTAssertNoThrow(try package.manifest.validate())
            XCTAssertNotNil(package.manifest.archetype, "Expected archetype on \(package.manifest.id)")
            XCTAssertFalse(package.fixtures.isEmpty, "Expected offline fixtures for \(package.manifest.id)")
            XCTAssertEqual(package.revisionDigest.utf8.count, 64)
            XCTAssertEqual(BuiltInCapabilities.package(id: package.manifest.id.rawValue), package)
            XCTAssertEqual(
                package.manifest.allowsAttachments,
                expectedAttachmentCaps.contains(package.manifest.id.rawValue),
                "Unexpected allowsAttachments flag on \(package.manifest.id)"
            )
        }

        // Verify the bundled 3-file catalog has no unindexed orphaned capability directories.
        let bundledRoot = try XCTUnwrap(BuiltInCapabilities.bundledRootURL())
        let fm = FileManager.default
        var discoveredIds: Set<String> = []
        for domainURL in try fm.contentsOfDirectory(at: bundledRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: domainURL.path, isDirectory: &isDir), isDir.boolValue else { continue }
            for pkgURL in try fm.contentsOfDirectory(at: domainURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                var pkgIsDir: ObjCBool = false
                guard fm.fileExists(atPath: pkgURL.path, isDirectory: &pkgIsDir), pkgIsDir.boolValue else { continue }
                discoveredIds.insert(pkgURL.lastPathComponent)
            }
        }
        XCTAssertEqual(discoveredIds, Set(expectedIds))
    }

    func testEveryStarterPackagePassesOfflineFixtureGrading() throws {
        let packages = BuiltInCapabilities.all
        let reports = try SiteCapabilityStore.grade(packages: packages)

        XCTAssertEqual(reports.count, packages.count)
        for report in reports {
            XCTAssertTrue(
                report.passed,
                "Capability \(report.id) failed grading: \(report.results)"
            )
            XCTAssertGreaterThan(report.totalFixtures, 0)
            XCTAssertEqual(report.passedFixtures, report.totalFixtures)
            for fixtureResult in report.results {
                XCTAssertTrue(
                    fixtureResult.passed,
                    "Fixture \(fixtureResult.name) on \(report.id) failed: \(fixtureResult.detail ?? "")"
                )
            }
        }
    }

    func testSchemaDriftTriggersReadOnlyBailoutWhileValidEmptyTimelineSucceeds() throws {
        let timeline = BuiltInCapabilities.xTimelineReadV1

        let corruptedEnvelope: JSONValue = .object([
            "mode": .string("project_network"),
            "capability": .string(timeline.manifest.id.rawValue),
            "params": .object(["maxItems": .int(10)]),
            "payload": .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/abc123/HomeTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "unexpected_container": .array([]),
                        ]),
                    ]),
                ]),
            ]),
        ])
        let bailoutResult = try EngramSandbox.transform(module: timeline.moduleSource, input: corruptedEnvelope)
        XCTAssertEqual(bailoutResult["ok"], .bool(false))
        XCTAssertFalse((bailoutResult["reason"]?.stringValue ?? "").isEmpty)

        let emptyValidEnvelope: JSONValue = .object([
            "mode": .string("project_network"),
            "capability": .string(timeline.manifest.id.rawValue),
            "params": .object(["maxItems": .int(10)]),
            "payload": .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/abc123/HomeTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "home": .object([
                                "home_timeline_urt": .object([
                                    "instructions": .array([]),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
        ])
        let emptyResult = try EngramSandbox.transform(module: timeline.moduleSource, input: emptyValidEnvelope)
        XCTAssertEqual(emptyResult["ok"], .bool(true))
        XCTAssertEqual(emptyResult["inspectedCount"], .int(0))
        XCTAssertEqual(emptyResult["output"], .object(["items": .array([])]))
    }

    func testPostCreateVerifyReadbackDistinguishesValidationRejectionFromUnknown() throws {
        let postCreate = BuiltInCapabilities.xPostCreateV1

        let absentEnvelope: JSONValue = .object([
            "mode": .string("verify_readback"),
            "capability": .string(postCreate.manifest.id.rawValue),
            "params": .object(["text": .string("Duplicate status body")]),
            "payload": .object([
                "dispatchResponse": .null,
                "domReadback": .object([
                    "composerOpen": .bool(true),
                    "composerError": .string("Duplicate status rejected by composer."),
                ]),
            ]),
        ])
        let absentResult = try EngramSandbox.transform(module: postCreate.moduleSource, input: absentEnvelope)
        XCTAssertEqual(absentResult["status"], .string("absent"))
        XCTAssertEqual(absentResult["output"], .null)
    }
}
