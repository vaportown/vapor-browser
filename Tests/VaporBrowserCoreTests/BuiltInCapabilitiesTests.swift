// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif
@testable import VaporBrowserCore
import XCTest

final class BuiltInCapabilitiesTests: XCTestCase {
    #if canImport(JavaScriptCore)
    func testSiteScriptsRejectLateBodiesEvenWhenTheDOMProvidesAFallback() throws {
        let readers = try ["x.lists.read@1", "x.dm.inbox.read@1", "x.dm.thread.read@1"].map { id in
            (try XCTUnwrap(BuiltInCapabilities.package(id: id)).manifest.rung2DomExtractorJS, 2)
        }
        let save = try XCTUnwrap(BuiltInCapabilities.package(id: "linkedin.post.engage@1")?.manifest)
        for (script, count) in readers + [(save.writePreflightDomJS, 1), (save.writeReadbackDomJS, 1)] {
            // Exercise the shipped bodies in a network-free context. Expire the
            // signal during json(), after fetch has successfully returned.
            let context = try XCTUnwrap(JSContext())
            let body = try XCTUnwrap(script)
            context.evaluateScript("""
                const params = {action:'save', postUrn:'fixture', conversationId:'1-2'};
                let polls = 0;
                const setTimeout = resolve => { polls++; resolve(); };
                const location = {href:'/i/lists', pathname:'/i/lists'};
                const document = {
                  cookie:'ct0=fixture; JSESSIONID=fixture',
                  querySelector: () => ({querySelector: () => ({getAttribute: () => ''}), querySelectorAll: () => []}),
                  querySelectorAll: s => s === 'script[src]' ? [{src:'https://abs.twimg.com/responsive-web/client-web/main.a.js'}] : []
                };
                const signals = [];
                const AbortSignal = {
                  timeout(ms) {
                    const signal = {ms, aborted:false, reason:new Error('body expired')};
                    signals.push(signal);
                    return signal;
                  }
                };
                const used = [];
                async function fetch(url, options) {
                  used.push(options.signal);
                  return {
                    ok:true, status:200,
                    text:async () => 'Bearer AAAAA' + 'Y'.repeat(64),
                    json:async () => {
                      if (options.signal) options.signal.aborted = true;
                      throw new Error('incomplete body');
                    }
                  };
                }
                var outcome = 'pending';
                (async () => {
                  \(body)
                })().then(() => outcome = 'accepted', error => outcome = error.message);
                """)
            XCTAssertNil(context.exception)
            XCTAssertEqual(context.evaluateScript("outcome")?.toString(), "body expired")
            XCTAssertEqual(context.evaluateScript("polls")?.toInt32(), 0)
            XCTAssertEqual(context.evaluateScript("used.length")?.toInt32(), Int32(count))
            XCTAssertEqual(context.evaluateScript("""
                signals.length === 1 && signals[0].ms === 15000 && used.every(s => s === signals[0])
                """)?.toBool(), true)
        }
    }
    #endif


    func testCatalogContainsValidatedStarterCapabilities() throws {
        let packages = BuiltInCapabilities.all
        XCTAssertEqual(packages.count, 136)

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
            "bluesky.dm.inbox.read@1",
            "bluesky.dm.thread.read@1",
            "bluesky.dm.send@1",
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
            "reddit.dm.inbox.read@1",
            "reddit.dm.thread.read@1",
            "reddit.dm.send@1",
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
            "instagram.dm.inbox.read@1",
            "instagram.dm.thread.read@1",
            "instagram.dm.send@1",
            "instagram.post.engage@1",
            "instagram.comment.create@1",
            "instagram.user.follow@1",
            "instagram.notifications.read@1",
            "instagram.saved.read@1",
            "instagram.search.read@1",
            "threads.feed.read@1",
            "threads.post.read@1",
            "threads.profile.read@1",
            "threads.post.create@1",
            "threads.comment.create@1",
            "threads.post.engage@1",
            "threads.user.follow@1",
            "threads.search.read@1",
            "threads.notifications.read@1",
            "ahrefs.keywords.overview@1",
            "ahrefs.site.overview@1",
            "ahrefs.site.backlinks@1",
            "ahrefs.site.refdomains@1",
            "ahrefs.site.organic_keywords@1",
            "ahrefs.site.top_pages@1",
            "ahrefs.site.competitors@1",
            "ahrefs.keywords.ideas@1",
            "ahrefs.keywords.serp@1",
            "ahrefs.rank_tracker.read@1",
            "ahrefs.site_audit.issues@1",
            "gsc.performance.queries@1",
            "hn.feed.read@1",
            "hn.post.read@1",
            "hn.profile.read@1",
            "hn.search.read@1",
            "hn.notifications.read@1",
            "hn.saved.read@1",
            "hn.comment.create@1",
            "hn.post.engage@1",
            "hn.post.create@1",
            "telegram.dm.inbox.read@1",
            "telegram.dm.thread.read@1",
            "telegram.dm.send@1",
            "whatsapp.dm.inbox.read@1",
            "whatsapp.dm.thread.read@1",
            "whatsapp.dm.send@1",
            "tiktok.feed.read@1",
            "tiktok.post.read@1",
            "tiktok.profile.read@1",
            "tiktok.search.read@1",
            "tiktok.notifications.read@1",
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

        XCTAssertNil(BuiltInCapabilities.starter(id: "x.unlisted.read@1"))
        XCTAssertNil(BuiltInCapabilities.starter(id: "../x/x.timeline.read@1"))
        for package in packages {
            XCTAssertEqual(package.source, .builtIn)
            XCTAssertNoThrow(try package.manifest.validate())
            XCTAssertNotNil(package.manifest.archetype, "Expected archetype on \(package.manifest.id)")
            XCTAssertFalse(package.fixtures.isEmpty, "Expected offline fixtures for \(package.manifest.id)")
            XCTAssertEqual(package.revisionDigest.utf8.count, 64)
            XCTAssertEqual(BuiltInCapabilities.package(id: package.manifest.id.rawValue), package)
            XCTAssertEqual(BuiltInCapabilities.starter(id: package.manifest.id.rawValue), package)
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

    func testOnlyReadsIgnoreRefusalsFromNamedPathPrefixes() throws {
        let post = BuiltInCapabilities.tiktokPostReadV1.manifest
        XCTAssertEqual(post.ignoredRefusalPaths, ["/tiktok/v1/im/"])
        XCTAssertEqual(BuiltInCapabilities.tiktokNotificationsReadV1.manifest.ignoredRefusalPaths, ["/tiktok/v1/im/"])
        XCTAssertTrue(BuiltInCapabilities.all.allSatisfy {
            $0.manifest.ignoredRefusalPaths.isEmpty || $0.manifest.id.domain == "tiktok"
        })

        func manifest(_ paths: [String], safety: String = "read", entry: String = "/home",
                      rule: String? = nil, tap: String = "/api/feed/") throws -> CapabilityManifest {
            let encode = { (value: [String]) in String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
            let rules = rule.map { #"[{"whenParamPresent":"tab","pathTemplate":"\#($0)"}]"# } ?? "[]"
            let json = """
                {"schemaVersion":1,"id":"example.page.read@1","summary":"Read a page.","allowedOrigins":["https://example.org"],
                 "safety":"\(safety)","entryPathTemplate":"\(entry)","entryPathRules":\(rules),
                 "rung1":{"tapUrlSubstrings":\(try encode([tap]))},"rung2DomExtractorJS":"return {};",
                 "ignoredRefusalPaths":\(try encode(paths))}
                """
            return try JSONDecoder().decode(CapabilityManifest.self, from: Data(json.utf8))
        }
        XCTAssertNoThrow(try manifest(["/api/im/"]).validate())
        XCTAssertNoThrow(try manifest(["/tiktok/v1/im/"], entry: "/@{{handle}}").validate())
        XCTAssertThrowsError(try manifest(["/api/im/"], safety: "write_confirmed").validate())
        let malformed = ["api/im/", "/", "//evil.example/", "/api/im", "/api/../x/", "/api/./x/", "/api/im/?x",
                         "/api//im/", String(repeating: "/a", count: 70) + "/"]
        for bad in malformed { XCTAssertThrowsError(try manifest([bad]).validate(), bad) }
        // At least two whole segments.
        XCTAssertThrowsError(try manifest(["/api/"]).validate())
        // Never a prefix that overlaps the read's own tapped endpoints.
        XCTAssertThrowsError(try manifest(["/api/feed/"]).validate())
        XCTAssertThrowsError(try manifest(["/api/feed/list/"]).validate())
        XCTAssertThrowsError(try manifest(["/api/feed/"], tap: "/api/feed/list/").validate())
        XCTAssertThrowsError(try manifest(["/api/im/"], tap: "/api/im").validate())
        // Never a prefix that covers an entry path, from the template or a rule.
        XCTAssertThrowsError(try manifest(["/home/inbox/"], entry: "/home/inbox/{{id}}").validate())
        XCTAssertThrowsError(try manifest(["/home/inbox/"], entry: "/home").validate())
        XCTAssertThrowsError(try manifest(["/inbox/all/"], rule: "/inbox/all").validate())
        XCTAssertThrowsError(try manifest((1...9).map { "/p/\($0)/" }).validate())

        // A manifest without the field encodes as before, so its digest does not change.
        let plain = try manifest([])
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(plain), encoding: .utf8))
        XCTAssertFalse(encoded.contains("ignoredRefusalPaths"))
        XCTAssertEqual(try JSONDecoder().decode(CapabilityManifest.self, from: Data(encoded.utf8)), plain)
    }

    func testIgnoredRefusalsAreOnlyPlainRefusalsFromTheListedService() {
        let origin = "https://www.tiktok.com"
        func ignores(_ status: Int, _ url: String, retryAfterMs: UInt64? = nil, matchesOperation: Bool = false) -> Bool {
            CapabilityRefusalPaths.ignores(
                status: status, retryAfterMs: retryAfterMs, url: url, operationOrigin: origin,
                matchesOperation: matchesOperation, prefixes: ["/tiktok/v1/im/"]
            )
        }
        let service = "https://www.tiktok.com/tiktok/v1/im/user/profile/?aid=1988"
        XCTAssertTrue(ignores(403, service))
        XCTAssertTrue(ignores(401, service))
        XCTAssertFalse(ignores(429, service), "A rate limit always stops the read")
        XCTAssertFalse(ignores(500, service))
        XCTAssertFalse(ignores(403, service, retryAfterMs: 1_000), "A requested delay always stops the read")
        XCTAssertFalse(ignores(403, service, matchesOperation: true), "The read's own endpoints always stop it")
        XCTAssertFalse(ignores(403, "https://im.tiktok.com/tiktok/v1/im/user/profile/"), "Another origin")
        XCTAssertFalse(ignores(403, "https://www.tiktok.com/tiktok/v1/imx/user/"), "Not a segment boundary")
        XCTAssertFalse(ignores(403, "https://www.tiktok.com/tiktok/v1/im"), "The bare service path")
        XCTAssertFalse(ignores(403, "https://www.tiktok.com/api/comment/list/"))
        // A 2xx response with an error envelope is never ignored. Only the HTTP status qualifies.
        XCTAssertFalse(ignores(200, service))
        XCTAssertFalse(CapabilityRefusalPaths.ignores(
            status: 403, retryAfterMs: nil, url: service, operationOrigin: origin, matchesOperation: false, prefixes: []
        ))
    }
}
