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
        XCTAssertEqual(HandoffLink.parse("HTTP://Example.com/x")?.scheme?.lowercased(), "http")
        XCTAssertEqual(HandoffLink.parse("http://localhost:8080/cb")?.absoluteString, "http://localhost:8080/cb")
    }

    func testRefusesAnythingThatIsNotAWebLink() {
        for text in ["", "   ", "not a link", "hello", "javascript:alert(1)", "JavaScript:void(0)",
                     "data:text/html,hi", "file:///etc/hosts", "about:blank", "ftp://example.com/file",
                     "vapor://open", "https://", "https://exa mple.com", "example"] {
            XCTAssertNil(HandoffLink.parse(text), text)
        }
    }
}
