// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import XCTest

final class DaemonReplyDecodingTests: XCTestCase {
    private func check(_ payload: String, file: StaticString = #filePath, line: UInt = #line) throws -> JSONValue? {
        let bytes = Data(#"{"ok":true,"data":\#(payload),"panelTabId":"tab"}"#.utf8)
        let ordinary = try JSONDecoder().decode(DaemonResult.self, from: bytes)
        let actual = try DaemonResult.decodeReply(bytes)
        XCTAssertEqual(actual, ordinary, file: file, line: line)
        return actual.data
    }

    func testElementsKeepOnlyTheirOwnFieldsAndPreserveIntegerPrecision() throws {
        let value = try check(#"""
        {"elements":[
            {"ref":"@e1","disabled":true,"height":4.25,"name":"Go"},
            {"ref":"@e2","disabled":false,"height":9007199254740993,"name":"New","1":null},
            {"ref":null,"disabled":"false","height":3.5,"name":{"text":"A"},"x":[false,1,null]},
            {"name":["B","C"],"x":"new","1":false,"\u96ea":"\ud83c\udf0d"}
        ]}
        """#)
        let items = try XCTUnwrap(value?["elements"]?.arrayValue)
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[1]["height"], .int(9_007_199_254_740_993))
        XCTAssertEqual(items[1]["1"], .null)
        XCTAssertEqual(items[2]["disabled"], .string("false"))
        XCTAssertNil(items[3]["ref"])
        XCTAssertEqual(items[3]["雪"], .string("🌍"))
    }

    func testAllTransitionsConsumeExactlyOneElementAndOneField() throws {
        let values = [#""label""#, "true", "false", "3", "4.25", "-9223372036854775808",
                      "null", "[1,2]", #"{"x":"nested"}"#]
        for a in values {
            for b in values {
                _ = try check("[\(a),\(a),\(b),\(a),null,\(b)]")
                _ = try check(#"[{"a":\#(a)},{"a":\#(a)},{"a":\#(b)},{"a":\#(a)}]"#)
            }
        }
    }

    func testFailuresAndUnknownFieldsRemainIntact() throws {
        _ = try check(#"{"":"empty key","rows":[{},{"a":"b","\u0061":4},{"a":"\u00e9"}]}"#)
        let bytes = Data(#"{"ok":false,"error":"not ready","data":null}"#.utf8)
        XCTAssertEqual(try DaemonResult.decodeReply(bytes), .failure("not ready"))
        for invalid in [
            #"{"ok":true,"data":[false,false,1e9999]}"#,
            #"{"ok":true,"data":[{"x":1},{"x":2},{"x":1e9999}]}"#,
            #"{"ok":true,"data":[[],{},[1,2]}"#,
            #"{"ok":true,"data":[{"x":false},{"x":"\udfff"}]}"#,
            #"{"ok":0,"data":["text"]}"#,
        ] {
            let data = Data(invalid.utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(DaemonResult.self, from: data))
            XCTAssertThrowsError(try DaemonResult.decodeReply(data))
        }
    }
}
