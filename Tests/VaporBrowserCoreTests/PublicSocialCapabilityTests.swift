// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import XCTest
@testable import VaporBrowserCore

final class PublicSocialCapabilityTests: XCTestCase {
    func testPublicReadsOnlyInspectTheRenderedPage() throws {
        for domain in ["instagram", "threads"] {
            for resource in ["feed", "post", "profile"] {
                let id = "\(domain).\(resource).read@1"
                let package = try XCTUnwrap(BuiltInCapabilities.package(id: id), id)
                let manifest = package.manifest
                XCTAssertEqual(manifest.archetype, "social.\(resource).read")
                XCTAssertEqual(manifest.allowedOrigins, ["https://www.\(domain).com"])
                XCTAssertEqual(manifest.safety, .read)
                XCTAssertNil(manifest.rung0ToolName)
                XCTAssertNil(manifest.rung1)
                XCTAssertNil(manifest.subjectProbe?.cookieName)
                XCTAssertNil(manifest.subjectProbe?.handleSelector)
                XCTAssertNotNil(manifest.rung2DomExtractorJS)
                XCTAssertTrue(manifest.rung2Steps.allSatisfy { $0.kind == .waitFor })
            }
        }
    }

    func testEntryPathsUseTheSelectedViewAndPreserveShortcodeCase() throws {
        func path(_ package: CapabilityPackage, _ params: [String: JSONValue]) throws -> String? {
            try SiteCapabilityStore.resolveEntryPath(manifest: package.manifest, params: params)
        }

        let account = ["handle": JSONValue.string("ada.dev")]
        XCTAssertEqual(try path(BuiltInCapabilities.instagramProfileReadV1, account), "/ada.dev/")
        XCTAssertEqual(try path(BuiltInCapabilities.instagramFeedReadV1, account), "/ada.dev/")
        XCTAssertEqual(try path(BuiltInCapabilities.threadsProfileReadV1, account), "/@ada.dev")
        XCTAssertEqual(try path(BuiltInCapabilities.threadsFeedReadV1, [:]), "/")
        XCTAssertEqual(try path(BuiltInCapabilities.threadsFeedReadV1, account), "/@ada.dev")
        let instagram = BuiltInCapabilities.instagramPostReadV1
        XCTAssertEqual(try path(instagram, ["shortcode": .string("C")]), "/p/C/")
        XCTAssertEqual(try path(instagram, ["shortcode": .string("Bx_1"), "kind": .string("reel")]), "/reel/Bx_1/")
        XCTAssertEqual(
            try path(BuiltInCapabilities.threadsPostReadV1, ["handle": .string("ada.dev"), "shortcode": .string("Bx_1")]),
            "/@ada.dev/post/Bx_1"
        )
    }
}
