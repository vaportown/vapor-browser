// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import XCTest

/// The catalog grader replays the fixtures. These tests check for missing cases
/// and replay selected reads with an unrecognized row format.
final class ProviderFixtureCoverageTests: XCTestCase {
    func testEachReadTransportCoversDataAndRejection() {
        for package in BuiltInCapabilities.all where package.manifest.safety == .read {
            let manifest = package.manifest
            let id = manifest.id.rawValue

            func checkProjection(_ mode: String) {
                let cases = package.fixtures.filter { $0.mode == mode }
                XCTAssertTrue(cases.contains {
                    $0.expectedOutput["ok"] != .bool(false) &&
                        ($0.expectedOutput["availability"] ?? .string("available")) == .string("available")
                }, "\(id) needs a successful \(mode) fixture.")
                XCTAssertTrue(cases.contains { $0.expectedOutput["ok"] == .bool(false) },
                              "\(id) needs a rejected \(mode) fixture.")
            }

            if let network = manifest.rung1 {
                if !network.tapUrlSubstrings.isEmpty || network.warmFetchEnabled {
                    checkProjection("project_network")
                }
                if network.warmFetchEnabled {
                    XCTAssertTrue(package.fixtures.contains {
                        $0.mode == "build_fetch" && $0.expectedOutput["path"]?.stringValue?.hasPrefix("/") == true
                    }, "\(id) needs a request for its in-tab fetch.")
                }
            }
            if manifest.rung2DomExtractorJS != nil || !manifest.rung2Steps.isEmpty {
                checkProjection("project_dom")
            }
        }
    }

    func testUnrecognizedRowsCannotProduceASuccessfulRead() throws {
        // Keep the valid page and target. Only the row format changes.
        let providers = ["x", "linkedin", "bluesky", "ahrefs", "gsc", "reddit", "substack"]
        let fields = ["articles", "users", "notifications", "restLists", "items", "messages", "followers", "people", "posts", "rows"]
        var cases: [(module: String, input: JSONValue)] = []
        var labels: [String] = []
        for package in BuiltInCapabilities.all where providers.contains(package.manifest.id.domain) {
            let id = package.manifest.id.rawValue
            let samples = package.fixtures.filter { $0.mode == "project_dom" && $0.expectedOutput["ok"] != .bool(false) }
            for field in fields {
                guard let sample = samples.first(where: { $0.rawPayload[field]?.arrayValue?.isEmpty == false }) else {
                    continue
                }
                var page = try XCTUnwrap(sample.rawPayload.objectValue)
                page[field] = .array([.object(["changed": .bool(true)])])
                cases.append((package.moduleSource, .object([
                    "mode": .string("project_dom"), "capability": .string(id),
                    "params": .object(sample.params), "payload": .object(page),
                ])))
                labels.append("\(id) accepted unrecognized \(field).")
            }
        }
        XCTAssertFalse(cases.isEmpty)
        let results = try runTransformsConcurrently(cases)
        for (result, label) in zip(results, labels) {
            XCTAssertEqual(result["ok"], .bool(false), label)
        }
    }

    func testEmptyAndMalformedNetworkCollectionsHaveDifferentOutcomes() throws {
        // The same endpoint, account, filters, and surrounding response must
        // accept an empty collection and reject a collection of unknown rows.
        let collections: [String: [String]] = [
            "x.timeline.read@1": ["instructions"],
            "x.bookmarks.read@1": ["instructions"],
            "x.notifications.read@1": ["instructions"],
            "x.profile.read@1": ["instructions"],
            "x.profile.relations.read@1": ["instructions"],
            "x.list.timeline.read@1": ["instructions"],
            "x.search.read@1": ["instructions"],
            "linkedin.dm.inbox.read@1": ["elements"],
            "linkedin.dm.thread.read@1": ["elements"],
            "bluesky.feed.read@1": ["feed"],
            "bluesky.search.read@1": ["posts", "actors"],
            "reddit.saved.read@1": ["children"],
            "substack.feed.read@1": ["items"],
            "substack.saved.read@1": ["posts"],
            "substack.search.read@1": ["items"],
            "substack.notifications.read@1": ["activityItems"],
            "substack.subscriptions.read@1": ["subscriptions"],
            "ahrefs.keywords.overview@1": ["rows"],
            "gsc.performance.queries@1": ["rows"],
        ]

        func replacingRows(in value: JSONValue, field: String, with rows: [JSONValue]) -> JSONValue {
            switch value {
            case .object(var object):
                if object[field]?.arrayValue?.isEmpty == false {
                    object[field] = .array(rows)
                    return .object(object)
                }
                return .object(object.mapValues { replacingRows(in: $0, field: field, with: rows) })
            case .array(let array):
                return .array(array.map { replacingRows(in: $0, field: field, with: rows) })
            default:
                return value
            }
        }

        var cases: [(module: String, input: JSONValue)] = []
        var expected: [(ok: Bool, label: String)] = []
        for package in BuiltInCapabilities.all {
            let id = package.manifest.id.rawValue
            guard let fields = collections[id] else { continue }
            for field in fields {
                let sample = try XCTUnwrap(package.fixtures.first {
                    $0.mode == "project_network" && $0.expectedOutput["ok"] != .bool(false) &&
                        replacingRows(in: $0.rawPayload, field: field, with: []) != $0.rawPayload
                }, "\(id) needs an example with nonempty \(field).")
                for rows in [[], [JSONValue.object(["changed": .bool(true)])]] {
                    let payload = replacingRows(in: sample.rawPayload, field: field, with: rows)
                    cases.append((package.moduleSource, .object([
                        "mode": .string(sample.mode), "capability": .string(id),
                        "params": .object(sample.params), "payload": payload,
                    ])))
                    expected.append((rows.isEmpty, "\(id) mishandled \(field) with \(rows.count) rows."))
                }
            }
        }
        XCTAssertEqual(cases.count, 2 * collections.values.reduce(0) { $0 + $1.count })
        let results = try runTransformsConcurrently(cases)
        for (result, check) in zip(results, expected) {
            XCTAssertEqual(result["ok"], .bool(check.ok), check.label)
        }
    }

    func testEachWriteCoversRefusalAndUncertainDispatch() {
        for package in BuiltInCapabilities.all where package.manifest.safety == .writeConfirmed {
            let id = package.manifest.id.rawValue
            let preflight = package.fixtures.filter { $0.mode == "verify_preflight" }
            let readback = package.fixtures.filter { $0.mode == "verify_readback" }
            for accepted in [true, false] {
                XCTAssertTrue(preflight.contains { $0.expectedOutput["ok"] == .bool(accepted) },
                              "\(id) needs a preflight fixture with ok = \(accepted).")
            }
            for status in ["applied", "unknown"] {
                XCTAssertTrue(readback.contains { $0.expectedOutput["status"] == .string(status) },
                              "\(id) needs a readback fixture with status = \(status).")
            }
        }
    }
}
