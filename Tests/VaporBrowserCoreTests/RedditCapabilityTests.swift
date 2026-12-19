// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import XCTest
@testable import VaporBrowserCore

final class RedditCapabilityTests: XCTestCase {
    private let writes = [
        BuiltInCapabilities.redditPostCreateV1,
        BuiltInCapabilities.redditCommentCreateV1,
        BuiltInCapabilities.redditPostEngageV1,
        BuiltInCapabilities.redditUserFollowV1,
    ]

    func testEntryPathsRespectTheRequestedView() throws {
        func path(_ package: CapabilityPackage, _ params: [String: JSONValue]) throws -> String? {
            try SiteCapabilityStore.resolveEntryPath(manifest: package.manifest, params: params)
        }

        let feed = BuiltInCapabilities.redditFeedReadV1
        XCTAssertEqual(try path(feed, [:]), "/")
        XCTAssertEqual(try path(feed, ["sort": .string("new")]), "/new/")
        XCTAssertEqual(try path(feed, ["subreddit": .string("swift")]), "/r/swift/")
        XCTAssertEqual(try path(feed, ["subreddit": .string("swift"), "sort": .string("top")]), "/r/swift/top/")
        let search = BuiltInCapabilities.redditSearchReadV1
        XCTAssertEqual(
            try path(search, ["query": .string("C++ & C"), "tab": .string("posts"), "sort": .string("new")]),
            "/search/?q=C%2B%2B%20%26%20C&type=posts&sort=new"
        )
        XCTAssertEqual(
            try path(search, ["query": .string("swift"), "tab": .string("people"), "sort": .string("relevance")]),
            "/search/?q=swift&type=people"
        )

        let target: [String: JSONValue] = ["subreddit": .string("swift"), "postId": .string("abc1234")]
        for package in [BuiltInCapabilities.redditPostReadV1, BuiltInCapabilities.redditCommentCreateV1,
                        BuiltInCapabilities.redditPostEngageV1] {
            XCTAssertEqual(try path(package, target), "/r/swift/comments/abc1234/")
        }
    }

    func testWritesUseScopedControlsAndRequireConfirmation() throws {
        for package in writes + [BuiltInCapabilities.redditDmSendV1] {
            let manifest = package.manifest
            let id = manifest.id.rawValue
            XCTAssertEqual(manifest.safety, .writeConfirmed, id)
            XCTAssertEqual(manifest.allowedOrigins, ["https://www.reddit.com"], id)
            XCTAssertNil(manifest.rung1, id)
            XCTAssertNotNil(manifest.writePreflightDomJS, id)
            XCTAssertNotNil(manifest.writeReadbackDomJS, id)
            for step in manifest.rung2Steps where step.kind != .waitFor && step.kind != .navigate {
                XCTAssertTrue([.checkedFill, .checkedClick].contains(step.kind), id)
                XCTAssertFalse(try XCTUnwrap(step.targetCheckJS, id).isEmpty)
                XCTAssertNil(step.locator?.matchIndex, id)
                let locator = try XCTUnwrap(step.locator, id)
                // A cssSelector never crosses a shadow root. Only scopeSelector
                // crosses open shadow roots, one `>>>` per root.
                XCTAssertFalse(locator.cssSelector?.contains(">>>") == true, id)
                XCTAssertTrue(locator.scopeSelector?.contains("{{viewerId}}") == true, id)
                for key in ["handle", "subreddit", "postId"] where manifest.parameters.contains(where: { $0.name == key }) {
                    XCTAssertTrue(locator.scopeSelector?.contains("{{" + key + "}}") == true, id)
                }
            }
        }
    }

    // The chat composer sits three open shadow roots deep, so every checked
    // step names the viewer and the room in a piercing scope.
    func testChatSendScopesTheComposerOfOneRoom() throws {
        let manifest = BuiltInCapabilities.redditDmSendV1.manifest
        XCTAssertEqual(manifest.archetype, "social.dm.send")
        let checked = manifest.rung2Steps.filter { [.checkedFill, .checkedClick].contains($0.kind) }
        XCTAssertEqual(checked.map(\.kind), [.checkedFill, .checkedClick])
        for step in manifest.rung2Steps where step.kind != .navigate {
            let scope = try XCTUnwrap(step.locator?.scopeSelector)
            XCTAssertEqual(scope.components(separatedBy: ">>>").count, 3, scope)
            XCTAssertTrue(scope.contains("rs-room[room=\"!{{roomLocal}}:reddit.com\"]"), scope)
            XCTAssertTrue(scope.contains("rs-message-composer[room=\"!{{roomLocal}}:reddit.com\"]"), scope)
        }
    }

    // The engine copies preflight `resolved` values into missing parameters for
    // the steps and the readback script. A resolved key named like an omitted
    // parameter would change what the readback script reads, as when a
    // resolved threadId turned a recipient lookup into a room lookup.
    func testResolvedValuesNeverShadowParameters() throws {
        for package in BuiltInCapabilities.all where package.manifest.safety == .writeConfirmed {
            let names = Set(package.manifest.parameters.map(\.name))
            for fixture in package.fixtures {
                guard case .object(let resolved)? = fixture.expectedOutput["resolved"] else { continue }
                let omitted = names.filter { fixture.params[$0] == nil }
                XCTAssertTrue(omitted.isDisjoint(with: resolved.keys), "\(package.manifest.id.rawValue) \(fixture.name)")
            }
        }
    }

    func testCheckedActionsRequireAUniqueScopeAndConfirmedWrite() throws {
        let original = BuiltInCapabilities.redditUserFollowV1.manifest
        func validate(_ step: CapabilityUIStep, safety: CapabilitySafety = .writeConfirmed) throws {
            try CapabilityManifest(
                id: original.id, summary: original.summary, allowedOrigins: original.allowedOrigins,
                safety: safety, subjectProbe: original.subjectProbe, parameters: original.parameters,
                rung2Steps: [step], writePreflightDomJS: original.writePreflightDomJS,
                writeReadbackDomJS: original.writeReadbackDomJS
            ).validate()
        }
        let step = try XCTUnwrap(original.rung2Steps.first)
        let locator = try XCTUnwrap(step.locator)
        try validate(step)
        XCTAssertThrowsError(try validate(step, safety: .read))
        for check in [nil, "  ", String(repeating: "x", count: 16_385)] {
            XCTAssertThrowsError(try validate(.init(kind: .checkedClick, locator: locator, targetCheckJS: check)))
        }
        for invalid in [
            SemanticLocator(role: "button", name: "Follow"),
            SemanticLocator(cssSelector: "button", scopeSelector: "main", matchIndex: "0"),
            SemanticLocator(role: "button", scopeSelector: "main"),
        ] {
            XCTAssertThrowsError(try validate(.init(kind: .checkedClick, locator: invalid, targetCheckJS: "return true")))
        }
        try validate(.init(kind: .checkedClick, locator: SemanticLocator(
            cssSelector: "button", scopeSelector: "rs-app >>> rs-room[room=\"a\"] >>> rs-message-composer, main"
        ), targetCheckJS: "return true"))
        for scope in [">>> main", "main >>>", "main >>> >>> form", "main >>>, form", "form, >>> main", "main >>>> form", "main >>> + form"] {
            XCTAssertThrowsError(try validate(.init(
                kind: .checkedClick, locator: SemanticLocator(cssSelector: "button", scopeSelector: scope), targetCheckJS: "return true"
            )), scope)
        }
        for kind in [CapabilityUIStep.Kind.checkedClick, .checkedFill, .click, .fill, .waitFor, .press] {
            XCTAssertThrowsError(try validate(.init(
                kind: kind, locator: SemanticLocator(cssSelector: "rs-app >>> button", scopeSelector: "main"),
                targetCheckJS: kind == .checkedClick || kind == .checkedFill ? "return true" : nil,
                paramName: kind == .checkedFill ? "text" : nil
            )), kind.rawValue)
        }
        XCTAssertThrowsError(try validate(.init(kind: .click, locator: locator, targetCheckJS: "return true")))
        XCTAssertThrowsError(try validate(.init(kind: .checkedFill, locator: locator, targetCheckJS: "return true")))
        XCTAssertThrowsError(try validate(.init(
            kind: .checkedClick, locator: locator, targetCheckJS: "return true", suppressFilePicker: true
        )))
    }

    func testPreflightRequiresTheSameViewerAndReadbackRejectsConflicts() throws {
        var cases: [(module: String, input: JSONValue)] = []
        var checks: [(id: String, field: String, value: JSONValue)] = []
        for package in writes {
            let id = package.manifest.id.rawValue
            let pre = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["resolved"] != nil }, id)
            let applied = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["status"] == .string("applied") }, id)
            func add(_ sample: CapabilityFixture, payload: [String: JSONValue], field: String, value: JSONValue) {
                cases.append((package.moduleSource, .object([
                    "mode": .string(sample.mode), "capability": .string(id),
                    "params": .object(sample.params), "payload": .object(payload),
                ])))
                checks.append((id, field, value))
            }

            var payload = try XCTUnwrap(pre.rawPayload.objectValue)
            XCTAssertNotNil(payload["dom"], id)
            payload["viewerHandle"] = .string("@t2_different")
            add(pre, payload: payload, field: "ok", value: .bool(false))
            var noAccount = try XCTUnwrap(payload["dom"]?.objectValue)
            noAccount["viewerId"] = .string("null")
            noAccount["owner"] = .string("null")
            payload["viewerHandle"] = .string("@null")
            payload["dom"] = .object(noAccount)
            add(pre, payload: payload, field: "ok", value: .bool(false))

            let readback = try XCTUnwrap(applied.rawPayload["domReadback"]?.objectValue, id)
            for (field, value) in ["signedOut": JSONValue.bool(true), "error": .bool(true), "actorMatches": .bool(false)] {
                var conflict = readback
                conflict[field] = value
                add(applied, payload: ["domReadback": .object(conflict)], field: "status", value: .string("unknown"))
            }
        }
        let results = try runTransformsConcurrently(cases)
        XCTAssertEqual(results.count, 20)
        for (result, check) in zip(results, checks) {
            XCTAssertEqual(result[check.field], check.value, check.id)
        }
    }

    func testNotificationsRefuseAnotherViewerAfterWaitingForTheList() async throws {
        let package = BuiltInCapabilities.redditNotificationsReadV1
        let sample = try XCTUnwrap(package.fixtures.first { $0.name == "new_replies" })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = SiteCapabilityStore(
            capabilitiesRootURL: directory.appendingPathComponent("capabilities"),
            historyStore: BrowserHistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite")),
            builtInPackages: [package],
            pacing: .testing
        )
        let origin = "https://www.reddit.com"
        let driver = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin + "/notifications/", signedOut: false, subject: "@t2_ada", handle: "@t2_ada"
        ))
        for (key, handle) in [("a", "t2_sam"), ("b", ""), ("c", "t2_ada")] {
            var payload = try XCTUnwrap(sample.rawPayload.objectValue)
            payload["observedViewerHandle"] = .string(handle)
            await driver.configureReadFaults(
                webMcpOutcome: .nilOutput, networkTapExchanges: [],
                warmFetchResponse: WarmFetchResponse(status: 403, mimeType: "application/json", body: "{}"),
                uiMacroSlice: .object(payload)
            )
            let result = try await store.run(
                request: CapabilityRunRequest(
                    key: String(repeating: key, count: 64), capability: package.manifest.id,
                    profile: "reddit", expectedSubject: "@t2_ada", params: sample.params
                ), driver: driver
            )
            if handle == "t2_ada" {
                XCTAssertEqual(result.state, .ok)
                XCTAssertNotNil(result.output)
            } else {
                XCTAssertEqual(result.state, .failed)
                XCTAssertEqual(result.reason, "subject_mismatch")
                XCTAssertNil(result.output)
            }
        }
    }

    func testNetworkReadsRequireTheProbedProfileBeforeRequestingData() throws {
        for package in [BuiltInCapabilities.redditSavedReadV1, BuiltInCapabilities.redditProfileReadV1] {
            let request = try XCTUnwrap(package.fixtures.first { $0.mode == "build_fetch" })
            let payload = try XCTUnwrap(request.rawPayload.objectValue)
            XCTAssertTrue(package.manifest.rung1?.tapUrlSubstrings.isEmpty == true)
            for subject in [JSONValue.null, .string("@other")] {
                var conflict = payload
                conflict["subject"] = subject
                XCTAssertEqual(try run(package, request, payload: conflict)["ok"], .bool(false))
            }
        }
    }

    func testSavedReaderRequiresBothTheAccountIDAndTheDashboardHandle() throws {
        let package = BuiltInCapabilities.redditSavedReadV1
        let report = try SiteCapabilityStore.grade(package: package)
        XCTAssertTrue(report.passed, "\(report.results)")
        let sample = try XCTUnwrap(package.fixtures.first { $0.name == "viewer_matches_requested_user" })
        let viewer: [String: JSONValue] = [
            "origin": .string("https://www.reddit.com"), "subject": .string("@t2_abc123"), "handle": .string("@Ada_Builder"),
        ]
        XCTAssertEqual(try run(package, sample, payload: viewer), sample.expectedOutput)
        for subject in [
            JSONValue.null, .string("@ada_builder"), .string("t2_abc123"), .string("@t2_"),
            .string("@t2_a/b"), .string("@t2_" + String(repeating: "a", count: 33)), .array([.string("@t2_abc123")]),
        ] {
            var invalid = viewer
            invalid["subject"] = subject
            XCTAssertEqual(try run(package, sample, payload: invalid)["ok"], .bool(false))
        }
        for handle in [JSONValue.null, .string("@other"), .string("@t2_abc123"), .string("@ada_builder ")] {
            var invalid = viewer
            invalid["handle"] = handle
            XCTAssertEqual(try run(package, sample, payload: invalid)["ok"], .bool(false))
        }
    }

    func testViewerIDProbeRequiresAnExclusiveBoundedSelectorAndAttributePair() throws {
        let original = BuiltInCapabilities.redditSavedReadV1.manifest
        let encoded = try JSONEncoder().encode(original)
        let saved = try XCTUnwrap(JSONDecoder().decode(CapabilityManifest.self, from: encoded).subjectProbe)
        let profile = try XCTUnwrap(BuiltInCapabilities.redditProfileReadV1.manifest.subjectProbe)
        let selector = try XCTUnwrap(profile.handleSelector)
        let attribute = try XCTUnwrap(profile.handleAttribute)
        XCTAssertEqual(saved.viewerIdSelector, selector)
        XCTAssertEqual(saved.viewerIdAttribute, attribute)
        XCTAssertEqual(saved.handleAttribute, "href")
        XCTAssertTrue(saved.handleSelector?.contains("/dashboard/") == true)

        func validate(selector: String?, attribute: String?, cookie: String? = nil) throws {
            let probe = SubjectProbeSpec(cookieName: cookie, viewerIdSelector: selector, viewerIdAttribute: attribute)
            try CapabilityManifest(
                id: original.id, summary: original.summary, allowedOrigins: original.allowedOrigins,
                safety: .read, subjectProbe: probe, rung1: original.rung1
            ).validate()
        }
        try validate(selector: nil, attribute: nil, cookie: "session")
        try validate(selector: selector, attribute: attribute)
        XCTAssertThrowsError(try validate(selector: selector, attribute: attribute, cookie: "session"))
        for invalid in [nil, "", "  ", "div\u{0}", String(repeating: "a", count: 1_025)] {
            XCTAssertThrowsError(try validate(selector: invalid, attribute: attribute))
        }
        for invalid in [nil, "", " ", "data id", "href]", String(repeating: "x", count: 129)] {
            XCTAssertThrowsError(try validate(selector: selector, attribute: invalid))
        }
    }

    func testStoredViewerIDAndPressedClicksRequireBoundedExclusiveSettings() throws {
        let original = try JSONEncoder().encode(BuiltInCapabilities.telegramDmSendV1.manifest)
        func validate(_ change: (inout [String: Any]) -> Void) throws {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            change(&object)
            let data = try JSONSerialization.data(withJSONObject: object)
            try JSONDecoder().decode(CapabilityManifest.self, from: data).validate()
        }
        func probe(_ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            { object in
                var probe = object["subjectProbe"] as? [String: Any] ?? [:]
                change(&probe)
                object["subjectProbe"] = probe
            }
        }
        func step(_ index: Int, value: Any?) -> (inout [String: Any]) -> Void {
            { object in
                var steps = object["rung2Steps"] as? [[String: Any]] ?? []
                steps[index]["value"] = value
                object["rung2Steps"] = steps
            }
        }
        try validate { _ in }
        XCTAssertEqual(BuiltInCapabilities.whatsappDmSendV1.manifest.subjectProbe?.viewerIdStorageKey, "last-wid-md")
        try validate(step(0, value: nil))
        for value in ["tap", "Press", ""] {
            XCTAssertThrowsError(try validate(step(0, value: value)), value)
        }
        XCTAssertThrowsError(try validate(probe { $0["cookieName"] = "session" }))
        XCTAssertThrowsError(try validate(probe { $0["viewerIdSelector"] = "#me"; $0["viewerIdAttribute"] = "data-id" }))
        for key in [nil, "", "a\u{1}b", String(repeating: "k", count: 129)] as [String?] {
            XCTAssertThrowsError(try validate(probe { $0["viewerIdStorageKey"] = key }), key ?? "nil")
        }
        for pattern in [nil, "", "\\d+", "(\\d+)(x)", "(", String(repeating: "a", count: 255) + "(b)"] as [String?] {
            XCTAssertThrowsError(try validate(probe { $0["viewerIdStoragePattern"] = pattern }), pattern ?? "nil")
        }
    }

    func testSavedReaderSharesTheRedditViewerLockAndCooldownAcrossProfiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let saved = BuiltInCapabilities.redditSavedReadV1
        let profile = BuiltInCapabilities.redditProfileReadV1
        let sample = try XCTUnwrap(saved.fixtures.first { $0.name == "viewer_matches_requested_user" })
        let origin = "https://www.reddit.com"
        let database = directory.appendingPathComponent("history.sqlite")
        func store(at time: UInt64 = 10_000) -> SiteCapabilityStore {
            SiteCapabilityStore(
                capabilitiesRootURL: directory.appendingPathComponent("capabilities"),
                historyStore: BrowserHistoryStore(databaseURL: database), builtInPackages: [saved, profile],
                pacing: .standard, clock: { time }
            )
        }
        let first = store(), second = store()
        let reader = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin + "/user/ada_builder/saved/", signedOut: false,
            subject: sample.rawPayload["subject"]?.stringValue, handle: sample.rawPayload["handle"]?.stringValue
        ))
        let other = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin + "/user/other/", signedOut: false, subject: "@t2_abc123", handle: "@t2_abc123"
        ))
        await reader.configureReadFaults(
            webMcpOutcome: .nilOutput, networkTapExchanges: [],
            warmFetchResponse: WarmFetchResponse(status: 429, mimeType: "application/json", body: "{}", retryAfterMs: 95_000),
            uiMacroSlice: .null
        )
        let competing = CapabilityRunRequest(
            key: String(repeating: "b", count: 64), capability: profile.manifest.id,
            profile: "other", params: ["handle": .string("other")]
        )
        await reader.setWarmFetchHook {
            do {
                _ = try await second.run(request: competing, driver: other)
                XCTFail("The saved reader and profile reader used the same account concurrently")
            } catch let busy as CapabilityDeferral {
                XCTAssertNil(busy.retryAfterMs)
            }
        }
        let receipt = try await first.run(request: CapabilityRunRequest(
            key: String(repeating: "a", count: 64), capability: saved.manifest.id, profile: "saved",
            expectedSubject: "@ada_builder", params: sample.params
        ), driver: reader)
        XCTAssertEqual(receipt.reason, "rate_limited")
        do {
            _ = try await store().run(request: competing, driver: other)
            XCTFail("The linked account retried during the provider cooldown")
        } catch let paused as CapabilityDeferral {
            XCTAssertEqual(paused.retryAfterMs, 95_000)
        }
        let counts = await other.counters()
        XCTAssertEqual(counts.acquiredTabs, 1)
        XCTAssertEqual(counts.totalRungExecutions, 0)

        // A shared cooldown never lets an old handle substitute for a changed viewer ID.
        await reader.setSnapshot(ViewerSubjectSnapshot(
            origin: origin, url: origin + "/user/ada_builder/saved/", signedOut: false,
            subject: "@t2_changed", handle: "@ada_builder"
        ))
        let changed = try await store(at: 105_000).run(request: CapabilityRunRequest(
            key: String(repeating: "c", count: 64), capability: saved.manifest.id, profile: "saved",
            expectedSubject: "@t2_abc123", params: sample.params
        ), driver: reader)
        XCTAssertEqual(changed.reason, "subject_mismatch")
        XCTAssertNil(changed.output)
        let requests = await reader.counters()
        XCTAssertEqual(requests.warmFetchCalls, 1)
    }

    func testLargeThreadsStopAtACompleteCommentWithinTheOutputLimit() throws {
        let package = BuiltInCapabilities.redditPostReadV1
        let sample = try XCTUnwrap(package.fixtures.first)
        var page = try XCTUnwrap(sample.rawPayload.objectValue)
        let text = String(repeating: "開", count: 500)
        page["comments"] = .array((0..<200).map { index in
            .object([
                "postId": .string("t3_abc1234"), "id": .string("t1_row\(index)"),
                "permalink": .string("/r/rust/comments/abc1234/comment/row\(index)/"), "text": .string(text),
            ])
        })
        var params = sample.params
        params["maxComments"] = .int(200)
        let result = try run(package, sample, payload: page, params: params)
        let output = try XCTUnwrap(result["output"])
        let comments = try XCTUnwrap(output["comments"]?.arrayValue)
        XCTAssertEqual(output["truncated"], .bool(true))
        XCTAssertEqual(output["commentCount"], .int(Int64(comments.count)))
        XCTAssertLessThan(comments.count, 200)
        XCTAssertEqual(comments.first?["id"], .string("t1_row0"))
        XCTAssertEqual(comments.last?["text"], .string(text))
    }

    private func run(
        _ package: CapabilityPackage, _ fixture: CapabilityFixture, payload: [String: JSONValue],
        params: [String: JSONValue]? = nil
    ) throws -> JSONValue {
        try EngramSandbox.transform(module: package.moduleSource, input: .object([
            "mode": .string(fixture.mode),
            "capability": .string(package.manifest.id.rawValue),
            "params": .object(params ?? fixture.params),
            "payload": .object(payload),
        ]), maxInputBytes: EngramSandbox.maxInputJSONBytes)
    }
}
