// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import XCTest

final class HTTPBodyReaderTests: XCTestCase {
    private func framing(_ headers: [String: String]) -> Result<HTTPBodyReader.Framing, HTTPBodyReader.BodyError> {
        HTTPBodyReader.framing(headers: headers, maxBodyBytes: 1_024)
    }

    func testFramingAcceptsOnlyExactlyChunked() throws {
        XCTAssertEqual(try framing(["transfer-encoding": "chunked"]).get(), .chunked)
        XCTAssertEqual(try framing(["transfer-encoding": " Chunked "]).get(), .chunked)
        for value in ["gzip, chunked", "chunked, chunked", "chunked;q=1", "identity", "gzip", ""] {
            guard case .failure(let problem) = framing(["transfer-encoding": value]) else {
                return XCTFail("accepted Transfer-Encoding '\(value)'")
            }
            XCTAssertEqual(problem.status, 501, value)
        }
        guard case .failure(let both) = framing(["transfer-encoding": "chunked", "content-length": "4"]) else {
            return XCTFail("accepted both Content-Length and Transfer-Encoding")
        }
        XCTAssertEqual(both.status, 400)
    }

    func testFramingValidatesContentLength() throws {
        XCTAssertEqual(try framing([:]).get(), .none)
        XCTAssertEqual(try framing(["content-length": "12"]).get(), .length(12))
        for value in ["-1", "1e3", "0x10", "", " ", "12 34", "+5"] {
            guard case .failure(let problem) = framing(["content-length": value]) else {
                return XCTFail("accepted Content-Length '\(value)'")
            }
            XCTAssertEqual(problem.status, 400, value)
        }
        guard case .failure(let tooBig) = framing(["content-length": "1025"]) else {
            return XCTFail("accepted an oversized Content-Length")
        }
        XCTAssertEqual(tooBig.status, 413)
    }

    func testContentLengthBodyArrivesAcrossPackets() {
        var reader = HTTPBodyReader(framing: .length(11))
        XCTAssertEqual(reader.consume(Data("hello".utf8)), .needMore)
        XCTAssertEqual(reader.consume(Data(" world, and more".utf8)), .complete(Data("hello world".utf8)))
        var empty = HTTPBodyReader(framing: .none)
        XCTAssertEqual(empty.consume(Data("ignored".utf8)), .complete(Data()))
    }

    func testChunkedBodyDecodesAtEveryPacketBoundary() {
        let wire = Data("4;ext=1\r\nWiki\r\n5\r\npedia\r\nE\r\n in\r\n\r\nchunks.\r\n0\r\nX-Trailer: 1\r\n\r\n".utf8)
        let expected = Data("Wikipedia in\r\n\r\nchunks.".utf8)
        for split in 0...wire.count {
            var reader = HTTPBodyReader(framing: .chunked)
            let first = reader.consume(wire.prefix(split))
            if split == wire.count {
                XCTAssertEqual(first, .complete(expected), "split \(split)")
                continue
            }
            XCTAssertEqual(first, .needMore, "split \(split)")
            XCTAssertEqual(reader.consume(wire.suffix(from: split)), .complete(expected), "split \(split)")
        }
    }

    func testChunkedBodyFedOneByteAtATime() {
        let wire = Data("3\r\nabc\r\n0\r\n\r\n".utf8)
        var reader = HTTPBodyReader(framing: .chunked)
        var last: HTTPBodyReader.Progress = .needMore
        for byte in wire {
            last = reader.consume(Data([byte]))
        }
        XCTAssertEqual(last, .complete(Data("abc".utf8)))
    }

    func testPlainAndExtendedSizesUseTheSameLimitsAcrossPackets() {
        let payload = Data(repeating: 0x41, count: 0xAF)
        for field in ["aF", "Af", "0000000000000AF", "00000000000000af", " \tAf \t;key=value"] {
            let wire = Data("\(field)\r\n".utf8) + payload + Data("\r\n0\r\n\r\n".utf8)
            var reader = HTTPBodyReader(framing: .chunked, maxBodyBytes: payload.count)
            for index in wire.indices {
                let end = wire.index(after: index)
                let expected: HTTPBodyReader.Progress = end == wire.endIndex ? .complete(payload) : .needMore
                XCTAssertEqual(reader.consume(wire[index..<end]), expected, field)
            }
            var small = HTTPBodyReader(framing: .chunked, maxBodyBytes: payload.count - 1)
            guard case .invalid(let status, _, _) = small.consume(wire) else {
                return XCTFail("accepted oversized chunk with size \(field)")
            }
            XCTAssertEqual(status, 413, field)
        }
        for field in ["8000000000000000", "a+f", "a f", "Af;é"] {
            var reader = HTTPBodyReader(framing: .chunked)
            guard case .invalid(let status, _, _) = reader.consume(Data("\(field)\r\n".utf8)) else {
                return XCTFail("accepted malformed size \(field)")
            }
            XCTAssertEqual(status, 400, field)
        }
    }

    func testChunkedBodyIsLinearInSize() {
        // 20,000 one-byte chunks used to be re-decoded from the start on every packet.
        let wire = Data((String(repeating: "1\r\nx\r\n", count: 20_000) + "0\r\n\r\n").utf8)
        XCTAssertEqual(wire.count, 120_005)
        var reader = HTTPBodyReader(framing: .chunked, maxBodyBytes: 1 << 20)
        var result: HTTPBodyReader.Progress = .needMore
        var offset = 0
        let started = Date()
        while offset < wire.count {
            let end = min(offset + 7, wire.count)
            result = reader.consume(wire.subdata(in: offset..<end))
            offset = end
        }
        XCTAssertEqual(result, .complete(Data(repeating: UInt8(ascii: "x"), count: 20_000)))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testChunkedBodyRequiresCRLFAfterEachChunk() {
        var reader = HTTPBodyReader(framing: .chunked)
        guard case .invalid(let status, _, let message) = reader.consume(Data("3\r\nabcXY0\r\n\r\n".utf8)) else {
            return XCTFail("accepted chunk data without its CRLF")
        }
        XCTAssertEqual(status, 400)
        XCTAssertTrue(message.contains("CRLF"), message)
        // Once failed, it stays failed.
        guard case .invalid = reader.consume(Data("\r\n".utf8)) else { return XCTFail("recovered after failure") }
    }

    func testChunkedBodyRejectsMalformedSizesAndOversizedBodies() {
        for wire in ["zz\r\nab\r\n0\r\n\r\n", "\r\n", "-1\r\n", "0x3\r\nabc\r\n0\r\n\r\n", "11111111111111111\r\n"] {
            var reader = HTTPBodyReader(framing: .chunked)
            guard case .invalid(let status, _, _) = reader.consume(Data(wire.utf8)) else {
                return XCTFail("accepted malformed chunked body \(wire.debugDescription)")
            }
            XCTAssertEqual(status, 400, wire.debugDescription)
        }
        var small = HTTPBodyReader(framing: .chunked, maxBodyBytes: 4)
        guard case .invalid(let status, _, _) = small.consume(Data("5\r\n".utf8)) else {
            return XCTFail("accepted a chunk beyond the size limit")
        }
        XCTAssertEqual(status, 413)
        var longLine = HTTPBodyReader(framing: .chunked)
        guard case .invalid = longLine.consume(Data(repeating: UInt8(ascii: "1"), count: 5_000)) else {
            return XCTFail("buffered an unbounded chunk size line")
        }
    }
}
