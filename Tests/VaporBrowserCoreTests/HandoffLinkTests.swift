// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import XCTest
@testable import VaporBrowserCore

final class HandoffLinkTests: XCTestCase {
    func testKeepsTheFragmentThatCarriesASignInCode() {
        let link = "https://example.com/magic-link#0123abcd:ZXhhbXBsZUBleGFtcGxlLmNvbQ=="
        XCTAssertEqual(HandoffLink.parse(link)?.absoluteString, link)
    }

    func testTrimsPastedWhitespaceAndAddsHTTPSToABareHost() {
        XCTAssertEqual(HandoffLink.parse("  example.com/verify?token=a1 \n")?.absoluteString,
                       "https://example.com/verify?token=a1")
        XCTAssertEqual(HandoffLink.parse("example.com:8443/cb")?.absoluteString, "https://example.com:8443/cb")
        XCTAssertEqual(HandoffLink.parse("HTTP://Example.com/x")?.scheme?.lowercased(), "http")
    }

    func testAcceptsLinksAsEmailAndLocalToolsWriteThem() {
        XCTAssertEqual(HandoffLink.parse("<https://example.com/verify?t=1>")?.absoluteString,
                       "https://example.com/verify?t=1")
        XCTAssertEqual(HandoffLink.parse("http://localhost:8080/cb")?.absoluteString, "http://localhost:8080/cb")
        XCTAssertEqual(HandoffLink.parse("https://intranet/cb")?.host, "intranet")
        XCTAssertNotNil(HandoffLink.parse("https://[::1]:8080/callback"))
        XCTAssertNotNil(HandoffLink.parse("http://127.0.0.1:5173/"))
        XCTAssertNotNil(HandoffLink.parse("https://xn--bcher-kva.example/login"))
    }

    func testRefusesAnythingThatIsNotAWebLink() {
        for text in ["", "   ", "not a link", "hello", "example", "javascript:alert(1)", "JavaScript:void(0)",
                     "data:text/html,hi", "file:///etc/hosts", "about:blank", "ftp://example.com/file",
                     "vapor://open", "https://", "https://exa mple.com", "<>"] {
            XCTAssertNil(HandoffLink.parse(text), text)
        }
    }

    func testRefusesEmailAddressesAndLinksThatHideTheirSite() {
        for text in ["mailto:someone@example.com", "someone@example.com", "vbscript:msgbox@x.com",
                     "https://accounts.example.com@other.example/login", "https://user:pass@example.com/",
                     "example.com@other.example/path"] {
            XCTAssertNil(HandoffLink.parse(text), text)
        }
    }
}
