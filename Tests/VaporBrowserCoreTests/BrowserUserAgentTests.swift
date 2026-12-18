// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

@testable import VaporBrowserCore
import XCTest

final class BrowserUserAgentTests: XCTestCase {
    private let macOS15 = OperatingSystemVersion(majorVersion: 15, minorVersion: 6, patchVersion: 0)
    private let macOS27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)

    func testUsesInstalledSafariMajorAndMinor() {
        XCTAssertEqual(
            BrowserUserAgent.applicationName(safariVersion: "27.2", operatingSystem: macOS27),
            "Version/27.2 Safari/605.1.15"
        )
        XCTAssertEqual(
            BrowserUserAgent.applicationName(safariVersion: "18.6.1", operatingSystem: macOS15),
            "Version/18.6 Safari/605.1.15"
        )
        XCTAssertEqual(
            BrowserUserAgent.applicationName(safariVersion: "26", operatingSystem: macOS27),
            "Version/26.0 Safari/605.1.15"
        )
    }

    func testFallsBackToSystemVersionFromMacOS26() {
        XCTAssertEqual(
            BrowserUserAgent.applicationName(safariVersion: nil, operatingSystem: macOS27),
            "Version/27.2 Safari/605.1.15"
        )
        XCTAssertNil(BrowserUserAgent.applicationName(safariVersion: nil, operatingSystem: macOS15))
    }

    func testRejectsMalformedSafariVersions() {
        for raw in ["", "beta", "27.x", "Version/27", "27 Safari", "123456.1"] {
            XCTAssertEqual(
                BrowserUserAgent.applicationName(safariVersion: raw, operatingSystem: macOS27),
                "Version/27.2 Safari/605.1.15",
                "Expected the system fallback for \(raw.debugDescription)"
            )
            XCTAssertNil(
                BrowserUserAgent.applicationName(safariVersion: raw, operatingSystem: macOS15),
                "Expected no application name for \(raw.debugDescription)"
            )
        }
    }

    func testReadsTheFirstSafariBundleThatExists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plist = dir.appendingPathComponent("Info.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleShortVersionString": "27.2"], format: .xml, options: 0
        ).write(to: plist)

        let missing = dir.appendingPathComponent("missing.plist").path
        XCTAssertEqual(BrowserUserAgent.installedSafariVersion(paths: [missing, plist.path]), "27.2")
        XCTAssertNil(BrowserUserAgent.installedSafariVersion(paths: [missing]))
    }
}
