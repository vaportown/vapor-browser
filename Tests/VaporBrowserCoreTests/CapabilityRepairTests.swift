// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

final class CapabilityRepairTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("capability-repair-\(UUID().uuidString)", isDirectory: true)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    private func package(
        _ version: Int = 1, manifest: CapabilityManifest? = nil, fixtures: [CapabilityFixture]? = nil
    ) throws -> CapabilityPackage {
        try CapabilityPackage(
            manifest: manifest ?? CapabilityManifest(
                id: CapabilityId(validating: "sample.feed.read@1"), summary: "Read the feed.",
                allowedOrigins: ["https://example.org"], safety: .read, rung2DomExtractorJS: "return {}"
            ),
            moduleSource: String(version),
            fixtures: fixtures ?? (1...version).map {
                CapabilityFixture(name: "schema-\($0)", mode: "project_dom", rawPayload: .int(Int64($0)), expectedOutput: .string("feed"))
            },
            source: version == 1 ? .builtIn : .userInstalled
        )
    }

    private func store(_ baseline: [CapabilityPackage]) -> SiteCapabilityStore {
        SiteCapabilityStore(
            capabilitiesRootURL: root, historyStore: BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.db")),
            builtInPackages: baseline, pacing: .testing
        ) { module, input in
            guard let version = Int64(module), let schema = input["payload"]?.intValue, schema <= version else {
                return .object(["ok": .bool(false)])
            }
            return .object(["ok": .bool(true), "output": .string("feed")])
        }
    }

    func testGradingRejectsBarePayloadThatRuntimeCannotProject() throws {
        let report = try SiteCapabilityStore.grade(package: package()) { _, _ in .string("feed") }
        XCTAssertFalse(report.passed)
    }

    func testExportUsesCompactJSONOnlyWhenItFitsAndIndentationDoesNot() throws {
        // The CLI suite also round-trips both multi-megabyte files through a running daemon.
        func check<T: Codable & Equatable>(_ value: T) throws {
            let compact = try CapabilityRepair.encode(value)
            let readable = try SiteCapabilityCompiler.editableJSON(value, maxBytes: .max)
            XCTAssertGreaterThan(readable.count, compact.count)
            let exact = try SiteCapabilityCompiler.editableJSON(value, maxBytes: compact.count)
            XCTAssertEqual(exact, compact)
            XCTAssertEqual(try JSONDecoder().decode(T.self, from: exact), value)
            XCTAssertThrowsError(try SiteCapabilityCompiler.editableJSON(value, maxBytes: compact.count - 1))
        }
        let sample = try package(2)
        try check(sample.manifest)
        try check(sample.fixtures)
    }

    func testPersonalSourceEditCannotActivateUngradedCode() async throws {
        let installed = try package()
        let catalog = store([])
        _ = try await catalog.install(package: installed)
        try Data("edited".utf8).write(to: root.appendingPathComponent("sample/sample.feed.read@1/project.js"))
        let loaded = try await store([]).inspect(id: installed.manifest.id)
        XCTAssertEqual(loaded.revisionDigest, installed.revisionDigest)
    }

    func testLegacyFolderCannotShadowBundledOperation() async throws {
        let shipped = try package()
        let folder = root.appendingPathComponent("sample/sample.feed.read@1")
        _ = try SiteCapabilityCompiler.writePackage(package(2), toDirectory: folder.path)
        do {
            _ = try await store([shipped]).inspect(id: shipped.manifest.id)
            XCTFail("Unreviewed files shadowed the bundled read")
        } catch is SiteCapabilityProblem {}
    }

    private func rejection(
        _ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line
    ) async -> String {
        do {
            try await action()
            XCTFail("Expected refusal", file: file, line: line)
        } catch let problem as SiteCapabilityProblem {
            return problem.message
        } catch {
            XCTFail("Unexpected error \(error)", file: file, line: line)
        }
        return ""
    }

    func testFilteredDiscoveryIsolatesLegacyStaleAndCorruptPackagesWithoutHidingAliases() async throws {
        let shipped = try package(), id = shipped.manifest.id
        let instagram = try package(manifest: CapabilityManifest(
            id: CapabilityId(validating: "instagram.posts.read@1"), summary: "Read posts.",
            allowedOrigins: ["https://www.instagram.com"], safety: .read, rung2DomExtractorJS: "return {}"
        ))
        let alias = try package(2, manifest: CapabilityManifest(
            id: CapabilityId(validating: "personal.posts.read@1"), summary: "Read posts.",
            allowedOrigins: ["https://m.instagram.com"], safety: .read, rung2DomExtractorJS: "return {}"
        ))
        let directory = root.appendingPathComponent("sample/sample.feed.read@1")
        _ = try SiteCapabilityCompiler.writePackage(shipped, toDirectory: directory.path)
        let personal = store([instagram])
        _ = try await personal.install(package: alias)
        func check(_ catalog: SiteCapabilityStore, recovery: String) async throws {
            let direct = try await catalog.list(domain: "  INstagram ")
            XCTAssertEqual(direct, [instagram.summary])
            let aliases = try await catalog.list(domain: "instagram.com")
            XCTAssertEqual(aliases, [instagram.summary, alias.summary])
            for filter in [nil, "", "sample", "example.org"] {
                let problem = await rejection { _ = try await catalog.list(domain: filter) }
                XCTAssertTrue(problem.contains(recovery))
            }
            _ = await rejection { _ = try await catalog.inspect(id: id) }
        }
        try await check(personal, recovery: "op install")
        _ = try await personal.install(package: shipped)
        // An upgrade adds a bundled ID that had a personal install.
        let upgraded = store([instagram, shipped])
        try await check(upgraded, recovery: "op restore")
        try Data("partial".utf8).write(to: directory.appendingPathComponent(CapabilityDirectory.active))
        try await check(upgraded, recovery: "op restore")
        try await check(personal, recovery: "op install")
    }

    func testRecoveryOfLegacyViewerReceiptsRequiresTheOriginalRequestAndObservedViewer() async throws {
        let db = BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.db"))
        let origin = "https://example.org"
        let driver = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin, signedOut: false, subject: "other", handle: "@other"
        ))
        for safety in [CapabilitySafety.read, .writeConfirmed] {
            let id = try CapabilityId(validating: safety == .read ? "sample.feed.read@1" : "sample.post.create@1")
            let manifest = CapabilityManifest(
                id: id, summary: "Work with posts.", allowedOrigins: [origin], safety: safety,
                parameters: [CapabilityParamSpec(name: "text", type: .string, summary: "Post text.")],
                rung2DomExtractorJS: "return {}"
            )
            let original = try package(manifest: manifest)
            // Test an upgraded projector and an unchanged write revision.
            let catalog = store([safety == .read ? try package(2, manifest: manifest) : original])
            let key = String(repeating: safety == .read ? "a" : "b", count: 64)
            let receipt = CapabilityReceipt(
                key: key, capability: id, revisionDigest: original.revisionDigest, profile: "work", origin: origin,
                subject: "viewer-id", handle: "@Viewer", state: safety == .read ? .ok : .unknown
            )
            // Before 0.13 the sorted signature omitted --subject, even when the caller supplied it.
            let payload = #"{"capability":"\#(id)","params":{"text":"post"},"profile":"work","revisionDigest":"\#(original.revisionDigest)"}"#
            let legacy = CapabilityRepair.digest(Data(payload.utf8))
            _ = try await db.saveStandaloneCapabilityReceipt(receipt, signature: legacy, nowMs: 1)
            func run(
                _ subject: String, text: String = "post", profile: String = "work", recover: Bool = true
            ) async throws -> CapabilityReceipt {
                try await catalog.run(request: CapabilityRunRequest(
                    key: key, capability: id, profile: profile, expectedSubject: subject,
                    params: ["text": .string(text)], recover: recover
                ), driver: driver)
            }
            for subject in ["viewer-id", "@viewer", "VIEWER"] {
                let recovered = try await run(subject)
                XCTAssertEqual(recovered, receipt)
            }
            _ = await rejection { _ = try await run("@other") }
            _ = await rejection { _ = try await run(" ") }
            _ = await rejection { _ = try await run("@viewer", text: "changed") }
            _ = await rejection { _ = try await run("@viewer", profile: "other") }
            _ = await rejection { _ = try await run("@viewer", recover: false) }
            let unchanged = try await db.lookupCapabilityReceipt(key: key, signature: legacy)
            XCTAssertEqual(unchanged, receipt)
        }
        let counters = await driver.counters()
        XCTAssertEqual(counters.acquiredTabs, 0)
        XCTAssertEqual(counters.totalRungExecutions, 0)
    }

    func testRecoveryCannotInferALegacyViewerOrRelaxANewerSubjectBinding() async throws {
        let db = BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.db"))
        let shipped = try package(), catalog = store([shipped]), id = shipped.manifest.id
        let origin = "https://example.org"
        let driver = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin, signedOut: false, subject: "viewer-id", handle: "@viewer"
        ))
        // The live tab cannot fill in missing evidence for a past result. A
        // newer signature with an explicit viewer must match exactly, too.
        let cases: [(CapabilityReceiptState, String?, String?, String?)] = [
            (.ok, nil, nil, nil),
            (.failed, "origin_mismatch", "@viewer", nil),
            (.failed, "subject_mismatch", "@viewer", nil),
            (.handoffRequired, "signed_out", "@viewer", nil),
            (.ok, nil, "@viewer", "viewer-id"),
        ]
        for (index, (state, reason, handle, expected)) in cases.enumerated() {
            let key = String(repeating: String(index), count: 64)
            let receipt = CapabilityReceipt(
                key: key, capability: id, revisionDigest: shipped.revisionDigest, profile: "work", origin: origin,
                handle: handle, state: state, reason: reason
            )
            let signature = try SiteCapabilityStore.requestSignature(
                capability: id, revisionDigest: shipped.revisionDigest, profile: "work", params: [:],
                expectedSubject: expected
            )
            _ = try await db.saveStandaloneCapabilityReceipt(receipt, signature: signature, nowMs: 1)
            for recover in [true, false] {
                let request = CapabilityRunRequest(
                    key: key, capability: id, profile: "work", expectedSubject: "@viewer", recover: recover
                )
                _ = await rejection { _ = try await catalog.run(request: request, driver: driver) }
            }
        }
        let counters = await driver.counters()
        XCTAssertEqual(counters.acquiredTabs, 0)
    }

    func testRepairSurvivesReopeningAndRestoreRejectsAStaleBase() async throws {
        let shipped = try package(), second = try package(2), third = try package(3)
        let id = shipped.manifest.id
        let first = store([shipped]), other = store([shipped])
        let updated = try await first.repair(package: second, base: shipped.revisionDigest)
        XCTAssertEqual(updated, second.summary)
        let list = try await other.list(domain: id.domain)
        XCTAssertEqual(list, [second.summary])
        let snapshot = try await other.bundled(id: id)
        XCTAssertEqual(snapshot, shipped)
        _ = await rejection { _ = try await other.repair(package: third, base: shipped.revisionDigest) }
        _ = try await other.repair(package: third, base: second.revisionDigest)
        _ = await rejection { _ = try await first.restore(id: id, base: second.revisionDigest) }
        let latest = try await first.inspect(id: id)
        XCTAssertEqual(latest, third)
        _ = try await first.restore(id: id, base: third.revisionDigest)
        let restored = try await other.inspect(id: id)
        XCTAssertEqual(restored, shipped)
    }

    func testRepairRequiresAnUnchangedReadWithIndependentEvidence() async throws {
        let shipped = try package(), second = try package(2)
        let id = shipped.manifest.id
        let catalog = store([shipped])
        let changed = CapabilityManifest(
            id: id, summary: "Read the feed.", allowedOrigins: ["https://elsewhere.example"], safety: .read,
            rung2DomExtractorJS: "return {}"
        )
        let fake = CapabilityFixture(name: "extra", mode: "project_dom", rawPayload: .int(1), expectedOutput: .string("feed"))
        let failing = CapabilityFixture(name: "failure", mode: "project_dom", rawPayload: .int(3), expectedOutput: .string("feed"))
        let transport = CapabilityFixture(name: "fetch", mode: "build_fetch", rawPayload: .int(2), expectedOutput: .string("feed"))
        for candidate in try [
            package(2, manifest: changed),
            package(2, fixtures: []),
            package(2, fixtures: shipped.fixtures),
            package(2, fixtures: shipped.fixtures + [fake]),
            package(2, fixtures: shipped.fixtures + [failing]),
            package(2, fixtures: shipped.fixtures + [transport]),
            package(2, fixtures: [second.fixtures[1]]),
            package(2, fixtures: second.fixtures + second.fixtures)
        ] {
            _ = await rejection { _ = try await catalog.repair(package: candidate, base: shipped.revisionDigest) }
        }
        let write = CapabilityManifest(
            id: id, summary: "Publish a post.", allowedOrigins: ["https://example.org"], safety: .writeConfirmed,
            rung2DomExtractorJS: "return {}"
        )
        let writer = try package(manifest: write)
        _ = await rejection {
            _ = try await self.store([writer]).repair(package: self.package(2, manifest: write), base: writer.revisionDigest)
        }
        let original = try await catalog.inspect(id: id)
        XCTAssertEqual(original, shipped)
    }

    func testTamperOrFixtureOnlyUpgradeBlocksActivationAndAllowsTargetedRecovery() async throws {
        let shipped = try package(), repaired = try package(2)
        let id = shipped.manifest.id, catalog = store([shipped])
        _ = try await catalog.repair(package: repaired, base: shipped.revisionDigest)
        let changedTests = try package(fixtures: shipped.fixtures + [
            CapabilityFixture(name: "more", mode: "project_dom", rawPayload: .int(1), expectedOutput: .string("feed"))
        ])
        XCTAssertEqual(shipped.revisionDigest, changedTests.revisionDigest)
        let upgraded = store([changedTests])
        let stale = await rejection { _ = try await upgraded.inspect(id: id) }
        let unrelated = try await upgraded.list(domain: "instagram")
        XCTAssertTrue(unrelated.isEmpty)
        let alias = await rejection { _ = try await upgraded.list(domain: "example.org") }
        XCTAssertEqual(alias, stale)
        let previousKey = try XCTUnwrap(stale.split(separator: " ").last.map(String.init))
        XCTAssertTrue(LearnedWorkflow.isDigest(previousKey))
        let path = root.appendingPathComponent("sample/sample.feed.read@1").appendingPathComponent(CapabilityDirectory.active)
        let bytes = try Data(contentsOf: path)
        let damaged = Data(bytes.dropLast())
        try damaged.write(to: path)
        let blocked = await rejection { _ = try await catalog.inspect(id: id) }
        let oldAppKey = try XCTUnwrap(blocked.split(separator: " ").last.map(String.init))
        let other = await rejection { _ = try await upgraded.inspect(id: id) }
        let newKey = try XCTUnwrap(other.split(separator: " ").last.map(String.init))
        XCTAssertNotEqual(oldAppKey, newKey)
        XCTAssertNotEqual(previousKey, newKey)
        _ = await rejection { _ = try await upgraded.restore(id: id, base: previousKey) }
        _ = await rejection { _ = try await upgraded.restore(id: id, base: oldAppKey) }
        XCTAssertEqual(try Data(contentsOf: path), damaged)
        _ = try await upgraded.restore(id: id, base: newKey)
        let restored = try await upgraded.inspect(id: id)
        XCTAssertEqual(restored, changedTests)
    }

    func testDirectoryLockAndInterruptedPublicationKeepLastApprovedRevision() async throws {
        let shipped = try package(), next = try package(2)
        let id = shipped.manifest.id, catalog = store([shipped])
        _ = try await catalog.repair(package: next, base: shipped.revisionDigest)
        let locked = try XCTUnwrap(CapabilityDirectory(root: root, id: id, writing: true))
        defer { withExtendedLifetime(locked) {} }
        let dir = root.appendingPathComponent("sample/sample.feed.read@1")
        try Data("partial".utf8).write(to: dir.appendingPathComponent(".package-interrupted"))
        _ = await rejection { _ = try await self.store([shipped]).restore(id: id, base: next.revisionDigest) }
        let retained = try await store([shipped]).inspect(id: id)
        XCTAssertEqual(retained, next)
    }

    func testDomainSymlinkCannotRedirectReadOrRepair() async throws {
        let manager = FileManager.default
        let shipped = try package(), id = shipped.manifest.id, catalog = store([shipped])
        let target = root.appendingPathComponent("elsewhere")
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: root.appendingPathComponent("sample"), withDestinationURL: target)
        _ = await rejection { _ = try await catalog.inspect(id: id) }
        _ = await rejection { _ = try await catalog.repair(package: self.package(2), base: shipped.revisionDigest) }
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: target.path), [])
    }

    func testRepairChangesTheProjectionAndKeepsTheBundledRequest() async throws {
        let origin = "https://example.org"
        let manifest = try CapabilityManifest(
            id: CapabilityId(validating: "sample.feed.read@1"), summary: "Read the feed.",
            allowedOrigins: [origin], safety: .read, rung1: Rung1Spec(warmFetchEnabled: true)
        )
        func projector(_ revision: Int) throws -> CapabilityPackage {
            try CapabilityPackage(
                manifest: manifest,
                moduleSource: """
                export function transform({mode, payload}) {
                    if (mode === "build_fetch") return {ok:true, path:"/feed", method:"\(revision == 1 ? "GET" : "POST")"};
                    if (payload[0].body.schema > \(revision)) return {ok:false};
                    return {ok:true, output:"feed"};
                }
                """,
                fixtures: (1...revision).map {
                    CapabilityFixture(
                        name: "schema-\($0)", mode: "project_network",
                        rawPayload: .array([.object(["body": .object(["schema": .int(Int64($0))])])]),
                        expectedOutput: .string("feed")
                    )
                },
                source: revision == 1 ? .builtIn : .userInstalled
            )
        }
        let shipped = try projector(1), changed = try projector(2)
        let catalog = SiteCapabilityStore(
            capabilitiesRootURL: root, historyStore: BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.db")),
            builtInPackages: [shipped], pacing: .testing
        )
        _ = try await catalog.repair(package: changed, base: shipped.revisionDigest)
        let driver = SimulatedCapabilityHostDriver(
            snapshot: ViewerSubjectSnapshot(origin: origin, url: origin, signedOut: false, subject: "viewer", handle: "@viewer")
        )
        await driver.configureReadFaults(
            webMcpOutcome: .nilOutput, networkTapExchanges: [],
            warmFetchResponse: WarmFetchResponse(status: 200, mimeType: "application/json", body: #"{"schema":2}"#),
            uiMacroSlice: .null
        )
        let request = CapabilityRunRequest(key: String(repeating: "a", count: 64), capability: manifest.id, profile: "sample")
        let receipt = try await catalog.run(request: request, driver: driver)
        XCTAssertEqual(receipt.output, .string("feed"))
        XCTAssertEqual(receipt.revisionDigest, changed.revisionDigest)
        let stats = await driver.counters()
        XCTAssertEqual(stats.warmFetchCalls, 1)
        XCTAssertEqual(stats.postWarmFetchCalls, 0)
    }

    func testHalfWrittenPersonalWorkspaceDoesNotMixRevisions() async throws {
        let original = try package(), newer = try package(2), catalog = store([])
        _ = try await catalog.install(package: original)
        let folder = root.appendingPathComponent("sample/sample.feed.read@1")
        let fixtures = folder.appendingPathComponent("fixtures.json")
        let keeper = root.appendingPathComponent("unchanged.json")
        try FileManager.default.moveItem(at: fixtures, to: keeper)
        let oldBytes = try Data(contentsOf: keeper)
        try FileManager.default.createSymbolicLink(at: fixtures, withDestinationURL: keeper)
        _ = await rejection { _ = try await catalog.install(package: newer) }
        let restored = try await store([]).inspect(id: original.manifest.id)
        XCTAssertEqual(restored.revisionDigest, original.revisionDigest)
        XCTAssertEqual(restored.fixtures, original.fixtures)
        XCTAssertEqual(try Data(contentsOf: keeper), oldBytes)
    }

    func testRecomputingAChecksumCannotReplaceTheBundledTests() async throws {
        let shipped = try package(), catalog = store([shipped])
        let id = shipped.manifest.id
        _ = try await catalog.repair(package: package(2), base: shipped.revisionDigest)
        let weakened = try package(3, fixtures: Array(package(3).fixtures.dropFirst()))
        let replacement = try CapabilityRepair.Snapshot(.repaired(
            package: weakened, bundled: CapabilityRepair.fingerprint(shipped)
        ))
        let path = root.appendingPathComponent("sample/sample.feed.read@1").appendingPathComponent(CapabilityDirectory.active)
        try CapabilityRepair.encode(replacement).write(to: path)
        _ = await rejection { _ = try await catalog.inspect(id: id) }
        _ = await rejection { _ = try await self.store([shipped]).inspect(id: id) }
    }

    func testGradingRejectsNegativeCountsEvenWhenTheFixtureRequestsOne() throws {
        let bad = CapabilityFixture(name: "bad", mode: "project_dom", rawPayload: .int(1),
                                    expectedInspectedCount: -1, expectedOutput: .string("feed"))
        let report = try SiteCapabilityStore.grade(package: package(fixtures: [bad])) { _, _ in
            .object(["ok": .bool(true), "inspectedCount": .int(-1), "output": .string("feed")])
        }
        XCTAssertFalse(report.passed)
    }

    func testLegacyPersonalFilesNeedAnExplicitInstallAndStayEditable() async throws {
        let personal = try package(2), catalog = store([])
        let folder = root.appendingPathComponent("sample/sample.feed.read@1")
        _ = try SiteCapabilityCompiler.writePackage(personal, toDirectory: folder.path)
        let id = personal.manifest.id
        let message = await rejection { _ = try await catalog.inspect(id: id) }
        XCTAssertTrue(message.contains("op install --dir"))
        _ = try await catalog.install(package: .loadFromDirectory(folder))
        let loaded = try await store([]).inspect(id: id)
        XCTAssertEqual(loaded, personal)
        let edit = folder.appendingPathComponent("project.js")
        try Data("work in progress".utf8).write(to: edit)
        let third = try package(3)
        _ = try await catalog.install(package: third)
        let reopened = try await store([]).inspect(id: id)
        XCTAssertEqual(reopened, third)
        XCTAssertEqual(try Data(contentsOf: edit), Data("work in progress".utf8))
    }

    func testPersonalActivationCannotReplaceANewBundledOperation() async throws {
        let shipped = try package(), id = shipped.manifest.id
        _ = try await store([]).install(package: package(2))
        let upgraded = store([shipped])
        let problem = await rejection { _ = try await upgraded.inspect(id: id) }
        XCTAssertTrue(problem.contains("op restore \(id) --base "))
        let key = try XCTUnwrap(problem.split(separator: " ").last.map(String.init))
        _ = try await upgraded.restore(id: id, base: key)
        let restored = try await store([shipped]).inspect(id: id)
        XCTAssertEqual(restored, shipped)
        let path = root.appendingPathComponent("sample/sample.feed.read@1/project.js")
        XCTAssertEqual(try Data(contentsOf: path), Data("2".utf8))
    }

    func testRepairCannotDropAnEarlierRegressionOrUseTheWrongParameters() async throws {
        let shipped = try package(), second = try package(2), catalog = store([shipped])
        _ = try await catalog.repair(package: second, base: shipped.revisionDigest)
        let addition = CapabilityFixture(name: "third", mode: "project_dom", rawPayload: .int(3), expectedOutput: .string("feed"))
        let unknownParam = CapabilityFixture(
            name: "third", mode: "project_dom", params: ["invented": .bool(true)],
            rawPayload: .int(3), expectedOutput: .string("feed")
        )
        for cases in [shipped.fixtures + [addition], second.fixtures + [unknownParam]] {
            _ = await rejection {
                _ = try await catalog.repair(package: self.package(3, fixtures: cases), base: second.revisionDigest)
            }
        }
        let latest = try await catalog.inspect(id: shipped.manifest.id)
        XCTAssertEqual(latest, second)
    }

    func testNoRepairWithoutAnIndependentBundledBaseline() async throws {
        let untested = try package(fixtures: [])
        let unusable = try package(fixtures: [
            CapabilityFixture(name: "unsupported", mode: "project_dom", rawPayload: .int(2), expectedOutput: .string("feed"))
        ])
        for prior in [untested, unusable] {
            let catalog = store([prior])
            let candidate = try package(3, fixtures: prior.fixtures + package(3).fixtures)
            _ = await rejection { _ = try await catalog.repair(package: candidate, base: prior.revisionDigest) }
        }
    }
}
