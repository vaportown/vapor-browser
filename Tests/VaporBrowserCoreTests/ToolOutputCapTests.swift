// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import XCTest

final class ToolOutputCapTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vapor-browser-cap-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testDefaultCapIs256KiB() {
        XCTAssertEqual(ToolOutputCap.defaultMaxBytes, 256 * 1024)
        XCTAssertEqual(ToolOutputCap.defaultMaxBytes, 262_144)
    }

    func testInlinePassthroughBelowCap() {
        let payload = "[\(String(repeating: "a", count: 1024))]"
        let result = ToolOutputCap.cap(payload, label: "snapshot", spillDirectory: tempDir)

        XCTAssertFalse(result.spilled)
        XCTAssertNil(result.spillPath)
        XCTAssertEqual(result.totalBytes, payload.utf8.count)
        XCTAssertEqual(result.text, payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.path))
    }

    func testExact256KiBBoundaryReturnsInlineUnchanged() {
        let payload = String(repeating: "x", count: ToolOutputCap.defaultMaxBytes)
        XCTAssertEqual(payload.utf8.count, 262_144)

        let result = ToolOutputCap.cap(payload, label: "snapshot", spillDirectory: tempDir)

        XCTAssertFalse(result.spilled)
        XCTAssertNil(result.spillPath)
        XCTAssertEqual(result.totalBytes, 262_144)
        XCTAssertEqual(result.text, payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.path))
    }

    func testOneByteOver256KiBSpillsToPrivateFile() throws {
        let payload = String(repeating: "y", count: ToolOutputCap.defaultMaxBytes + 1)
        XCTAssertEqual(payload.utf8.count, 262_145)

        let result = ToolOutputCap.cap(
            payload,
            label: "snapshot",
            fileExtension: "txt",
            spillDirectory: tempDir
        )

        XCTAssertTrue(result.spilled)
        XCTAssertEqual(result.totalBytes, 262_145)
        let spillPath = try XCTUnwrap(result.spillPath)
        XCTAssertTrue(spillPath.hasPrefix(tempDir.path))
        XCTAssertTrue(spillPath.hasSuffix(".txt"))
        XCTAssertTrue(result.text.contains(spillPath))
        XCTAssertTrue(result.text.contains("262145 bytes"))
        XCTAssertTrue(result.text.contains("262144-byte cap"))
        XCTAssertLessThan(result.text.utf8.count, ToolOutputCap.defaultMaxBytes)

        // Verify spilled file is readable and matches the full payload byte-for-byte.
        let diskData = try Data(contentsOf: URL(fileURLWithPath: spillPath))
        XCTAssertEqual(String(decoding: diskData, as: UTF8.self), payload)

        // Verify private POSIX permissions (0o600 file in 0o700 directory).
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: spillPath)
        let filePerms = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(filePerms, 0o600)

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: tempDir.path)
        let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirPerms, 0o700)
    }

    func testUTF8SafePrefixNeverSplitsMultiByteOrGraphemeClusters() {
        // 1-byte 'a', 2-byte 'é', 3-byte '中', 4-byte '🚀', 25-byte ZWJ family emoji.
        let sample = "aé中🚀👨‍👩‍👧‍👦z"
        let total = sample.utf8.count

        for limit in 0...(total + 2) {
            let prefix = ToolOutputCap.utf8SafePrefix(sample, maxBytes: limit)
            XCTAssertLessThanOrEqual(prefix.utf8.count, limit, "limit=\(limit)")
            XCTAssertTrue(sample.hasPrefix(prefix), "limit=\(limit)")
            // Round-trip through UTF-8 data must be exact.
            XCTAssertEqual(String(data: Data(prefix.utf8), encoding: .utf8), prefix)
        }

        XCTAssertEqual(ToolOutputCap.utf8SafePrefix(sample, maxBytes: 0), "")
        XCTAssertEqual(ToolOutputCap.utf8SafePrefix(sample, maxBytes: 1), "a")
        XCTAssertEqual(ToolOutputCap.utf8SafePrefix(sample, maxBytes: 2), "a") // 'é' needs 2 bytes (total 3)
        XCTAssertEqual(ToolOutputCap.utf8SafePrefix(sample, maxBytes: 3), "aé")
        XCTAssertEqual(ToolOutputCap.utf8SafePrefix(sample, maxBytes: 5), "aé") // '中' needs 3 bytes (total 6)
        XCTAssertEqual(ToolOutputCap.utf8SafePrefix(sample, maxBytes: 6), "aé中")
        XCTAssertEqual(ToolOutputCap.utf8SafePrefix(sample, maxBytes: 9), "aé中") // '🚀' needs 4 bytes (total 10)
        XCTAssertEqual(ToolOutputCap.utf8SafePrefix(sample, maxBytes: 10), "aé中🚀")
    }

    func testOversizedMultiByteUTF8PayloadSpillsIntactWithSafePreview() throws {
        // Each "🚀中" is 7 UTF-8 bytes.
        let chunk = "🚀中"
        let payload = String(repeating: chunk, count: 50) // 350 bytes
        let result = ToolOutputCap.cap(
            payload,
            label: "logs",
            fileExtension: "json",
            maxBytes: 100,
            previewBytes: 25,
            spillDirectory: tempDir
        )

        XCTAssertTrue(result.spilled)
        XCTAssertEqual(result.totalBytes, 350)
        let spillPath = try XCTUnwrap(result.spillPath)
        XCTAssertTrue(spillPath.hasSuffix(".json"))

        // 25 bytes fits 3 full "🚀中" (21 bytes) + "🚀" (4 bytes) = 25 bytes exactly.
        XCTAssertTrue(result.text.hasPrefix("🚀中🚀中🚀中🚀\n\n[Output truncated:"))
        XCTAssertEqual(String(data: Data(result.text.utf8), encoding: .utf8), result.text)

        let diskPayload = try String(contentsOfFile: spillPath, encoding: .utf8)
        XCTAssertEqual(diskPayload, payload)
    }

    func testDiskWriteFailureStillReturnsBoundedPreview() {
        struct DiskFull: Error, LocalizedError {
            var errorDescription: String? { "No space left on device" }
        }

        let payload = String(repeating: "z", count: 500)
        let result = ToolOutputCap.cap(
            payload,
            label: "snapshot",
            maxBytes: 100,
            previewBytes: 32,
            spillDirectory: tempDir,
            writeFile: { _, _ in throw DiskFull() }
        )

        XCTAssertFalse(result.spilled)
        XCTAssertNil(result.spillPath)
        XCTAssertEqual(result.totalBytes, 500)
        XCTAssertTrue(result.text.hasPrefix(String(repeating: "z", count: 32)))
        XCTAssertTrue(result.text.contains("No space left on device"))
        XCTAssertLessThan(result.text.utf8.count, payload.utf8.count)
    }

    func testExtractToolNameFromMcpRequests() {
        let snapshotReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"browser_snapshot","arguments":{"tabId":"tab_1"}}}"#.utf8)
        XCTAssertEqual(ToolOutputCap.extractToolName(from: snapshotReq), "browser_snapshot")

        let logsReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"browser_logs","arguments":{"tabId":"tab_1"}}}"#.utf8)
        XCTAssertEqual(ToolOutputCap.extractToolName(from: logsReq), "browser_logs")

        let listReq = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#.utf8)
        XCTAssertNil(ToolOutputCap.extractToolName(from: listReq))

        XCTAssertNil(ToolOutputCap.extractToolName(from: Data("not json".utf8)))
    }

    func testSmallResponseShortcutAppliesOnlyToUTF8() throws {
        let text = String(repeating: "雪", count: 400)
        let result = McpCallToolResult.text(text)
        let reply = McpResponse.success(id: .int(3), result: try .fromEncodable(result))
        let utf8 = try JSONEncoder().encode(reply)
        let utf16 = try XCTUnwrap(String(decoding: utf8, as: UTF8.self).data(using: .utf16))
        XCTAssertLessThan(utf16.count, text.utf8.count)
        XCTAssertEqual(ToolOutputCap.capMcpResponse(utf8, toolName: "browser_logs", maxBytes: utf8.count), utf8)
        let capped = ToolOutputCap.capMcpResponse(utf16, toolName: "browser_logs", maxBytes: utf16.count,
                                                 previewBytes: 24, spillDirectory: tempDir)
        let json = try JSONDecoder().decode(JSONValue.self, from: capped)
        let note = try XCTUnwrap(json["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertTrue(note.contains("1200 bytes exceeded"))
    }

    func testCapMcpResponseSpillsSnapshotAndLogsAndLeavesOtherToolsUntouched() throws {
        let largeText = String(repeating: "line\n", count: 400) // 2000 bytes
        let responseObj: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .int(7),
            "result": .object([
                "content": .array([
                    .object(["type": .string("text"), "text": .string(largeText)]),
                ]),
            ]),
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let responseData = try encoder.encode(responseObj)

        // Small cap: browser_snapshot spills.
        let cappedSnapshot = ToolOutputCap.capMcpResponse(
            responseData,
            toolName: "browser_snapshot",
            maxBytes: 256,
            previewBytes: 64,
            spillDirectory: tempDir
        )
        let decodedSnapshot = try JSONDecoder().decode(JSONValue.self, from: cappedSnapshot)
        let snapshotText = try XCTUnwrap(decodedSnapshot["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertTrue(snapshotText.contains("2000 bytes exceeded 256-byte cap"))
        XCTAssertTrue(snapshotText.contains(tempDir.path))

        // Small cap: browser_logs spills.
        let cappedLogs = ToolOutputCap.capMcpResponse(
            responseData,
            toolName: "browser_logs",
            maxBytes: 256,
            previewBytes: 64,
            spillDirectory: tempDir
        )
        let decodedLogs = try JSONDecoder().decode(JSONValue.self, from: cappedLogs)
        let logsText = try XCTUnwrap(decodedLogs["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertTrue(logsText.contains("2000 bytes exceeded 256-byte cap"))

        // Within cap: returned byte-for-byte unchanged.
        let unchanged = ToolOutputCap.capMcpResponse(
            responseData,
            toolName: "browser_snapshot",
            maxBytes: 4096,
            previewBytes: 64,
            spillDirectory: tempDir
        )
        XCTAssertEqual(unchanged, responseData)

        // Uncapped tool: returned byte-for-byte unchanged even when over maxBytes.
        let otherTool = ToolOutputCap.capMcpResponse(
            responseData,
            toolName: "browser_eval",
            maxBytes: 256,
            previewBytes: 64,
            spillDirectory: tempDir
        )
        XCTAssertEqual(otherTool, responseData)
    }
}
