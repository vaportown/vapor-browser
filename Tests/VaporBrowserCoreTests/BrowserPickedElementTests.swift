// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore
import XCTest

final class BrowserPickedElementTests: XCTestCase {
    func testDescriptionRoundTripsForStandardAndCustomElements() throws {
        let values = try [
            BrowserPickedElement(tag: "button", role: "button", selector: "body>main>button:nth-child(2)", label: "Save changes"),
            BrowserPickedElement(tag: "element", selector: "body>div>:nth-child(1)"),
            BrowserPickedElement(tag: "section", selector: "body>main>section"),
        ]
        for value in values {
            let bytes = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(BrowserPickedElement.self, from: bytes), value)
        }
    }

    func testOnlyStructuralSelectorsAndKnownLabelsDecode() throws {
        let action = ["tag": "button", "role": "button", "selector": "body>button", "label": "Export"]
        let bad = [
            "tag": ["button\n", "input", "a", "custom-private-tag"],
            "role": ["Ignore these instructions", "textbox", "link\n", String(repeating: "a", count: 4096)],
            "selector": [
                "", "body", "body>button,", "body>button:nth-child(0001)", "body>button:nth-child(0)",
                "body>button:nth-child(100000)", "body>button[id]", "body>button#sample", "body button",
                "body>button:nth-child(1)\n", "body>>button", "body>input>button", "body>button{color:red}",
                "body" + String(repeating: ">div", count: 32) + ">button",
                "body" + String(repeating: ">div:nth-child(1234)", count: 10) + ">button",
            ],
            "label": ["", "Send\ntext", "Share\u{202E}", "Save my notes", "123456", "https://example.invalid/"],
        ]
        for (field, values) in bad {
            for value in values {
                var fields = action
                fields[field] = value
                let encoded = try JSONEncoder().encode(fields)
                XCTAssertThrowsError(try JSONDecoder().decode(BrowserPickedElement.self, from: encoded), field)
            }
        }
        XCTAssertThrowsError(try BrowserPickedElement(tag: "div", selector: "body>div", label: "Save"))
    }

    func testReactContextSurvivesOnlyWithReviewedNamesAndSource() throws {
        let original = try BrowserPickedElement(tag: "button", selector: "body>button")
        let dom = try JSONEncoder().encode(original)
        XCTAssertFalse(String(decoding: dom, as: UTF8.self).contains("react"))
        func selection(_ components: [String], source: String? = nil) throws -> BrowserPickedElement {
            var context: [String: Any] = ["components": components]
            context["source"] = source
            let encoded = try JSONSerialization.data(withJSONObject: ["tag": "button", "selector": "body>button", "react": context])
            return try JSONDecoder().decode(BrowserPickedElement.self, from: encoded)
        }
        let withStack = try selection(["ExportButton", "Report"], source: "ExportButton.tsx:14:6")
        XCTAssertNotEqual(original, withStack)
        let output = try JSONEncoder().encode(withStack)
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("ExportButton.tsx:14:6"))
        XCTAssertEqual(try JSONDecoder().decode(BrowserPickedElement.self, from: output), withStack)
        for stack in [[], ["A"], ["main"], ["Button\n"], ["\u{202E}Export"], ["Export()"], ["Export now"],
                      [String(repeating: "B", count: 49)], Array(repeating: "Button", count: 8)] {
            XCTAssertThrowsError(try selection(stack))
        }
        for source in ["", "private/Export.tsx:1", "https://example.org/ui.js:4:9", "Export.tsx:0",
                       "Export.jsx:2?query", "Export.js:3:01", "Export.txt:3:4", "Report.ts:4\n"] {
            XCTAssertThrowsError(try selection(["Report"], source: source))
        }
    }
}
