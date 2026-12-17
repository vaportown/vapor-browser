// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Dispatch
import Foundation
import VaporBrowserCore
import XCTest

final class McpStdioReadsTests: XCTestCase {
    private func call(_ id: String, _ name: String, _ tab: String) -> Data {
        Data(#"{"jsonrpc":"2.0","id":"\#(id)","method":"tools/call","params":{"name":"browser_\#(name)","arguments":{"tabId":"\#(tab)","selector":"body"}}}"#.utf8)
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [Data] = []
        func append(_ data: Data) { lock.withLock { lines.append(data) } }
        var values: [Data] { lock.withLock { lines } }
    }

    func testOnlyIdentifiedTabReadsMayOverlap() throws {
        func key(_ data: Data) throws -> String? {
            try JSONDecoder().decode(McpRequest.self, from: data).readTab
        }
        for name in ["snapshot", "wait", "logs"] {
            XCTAssertEqual(try key(call("id", name, "a")), "a")
            XCTAssertNil(try key(call("id", name, "")))
        }
        for name in ["open", "eval", "click", "type", "close", "screenshot", "future"] {
            XCTAssertNil(try key(call("id", name, "a")))
        }
        let logs = String(decoding: call("id", "logs", "a"), as: UTF8.self)
        for (original, replacement) in [
            (#""id":"id","#, ""), ("2.0", "1.0"), ("tools/call", "ping"),
            (#""tabId":"a""#, #""tabId":"a","clear":true"#),
        ] {
            XCTAssertNil(try key(Data(logs.replacingOccurrences(of: original, with: replacement).utf8)))
        }
    }

    func testOtherTabCanFinishWhileSameTabWaitsAndChangesStayOrdered() {
        let slow = call("slow", "wait", "first")
        let same = call("same", "snapshot", "first")
        let fast = call("fast", "snapshot", "other")
        let action = call("change", "click", "other")
        let bad = Data("{".utf8)
        let end = call("last", "logs", "first")
        let lines = [slow, same, fast, action, bad, end]
        let gate = AsyncStream<Void>.makeStream()
        let log = Log()
        let done = expectation(description: "EOF drained every accepted request")
        DispatchQueue.global().async {
            var input = lines.makeIterator()
            McpStdioReads.run(read: { input.next() }, reply: { data, _ in
                if data == slow { for await _ in gate.stream {} }
                if data == same { XCTAssertTrue(log.values.contains(fast)) }
                if data == action { XCTAssertEqual(log.values, [fast, slow, same]) }
                return data
            }, write: { data in
                log.append(data)
                if data == fast { gate.continuation.finish() }
            })
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        gate.continuation.finish()
        XCTAssertEqual(log.values, [fast, slow, same, action, bad, end])
    }

    func testSlowOutputLimitsIntakeAndFlushesEachLineOnce() {
        let lines = (0..<200).map { call(String($0), "snapshot", "tab_\($0)") }
        let full = DispatchSemaphore(value: 0)
        let log = Log()
        let done = expectation(description: "reader recovered when stdout resumed")
        DispatchQueue.global().async {
            var read = 0
            McpStdioReads.run(read: {
                guard read < lines.count else { return nil }
                defer { read += 1 }
                // At most one buffered line beyond the four active requests.
                XCTAssertLessThanOrEqual(read - log.values.count, McpStdioReads.capacity)
                if read == McpStdioReads.capacity { full.signal() }
                return lines[read]
            }, reply: { data, _ in data }, write: { data in
                if log.values.isEmpty { XCTAssertEqual(full.wait(timeout: .now() + 3), .success) }
                log.append(data)
            })
            done.fulfill()
        }
        wait(for: [done], timeout: 8)
        XCTAssertEqual(log.values.count, lines.count)
        XCTAssertEqual(Set(log.values), Set(lines))
    }
}
