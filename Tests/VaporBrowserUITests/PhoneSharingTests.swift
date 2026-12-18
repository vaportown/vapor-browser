// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Darwin
import Foundation
import VaporTabLink
import XCTest
@testable import VaporBrowserUI

final class PhoneSharingTests: XCTestCase {
    private static let example = #"{"account_id":"one","device_id":"iphone","host_id":"Home Mac","host_device_id":"mac","envelope":"AQI="}"#

    func testAdmissionRequiresAllFiveDistinctFieldsAndCanonicalEnvelope() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let text = Self.example
        let good = try PhoneEnvelope(Data(text.utf8))
        XCTAssertEqual(good.context.hostID, "Home Mac")
        XCTAssertEqual(good.bytes, Data([1, 2]))
        for bad in [
            text + "{}",
            text.replacingOccurrences(of: "AQI=", with: "AQJ="),
            text.replacingOccurrences(of: "AQI=", with: ""),
            text.replacingOccurrences(of: "AQI=", with: Data(repeating: 0, count: 8193).base64EncodedString()),
            text.replacingOccurrences(of: "iphone", with: "mac"),
            text.replacingOccurrences(of: "Home Mac", with: #"Home\u0000Mac"#),
            text.replacingOccurrences(of: "device_id\"", with: "unknown\""),
            text.replacingOccurrences(of: "host_device_id", with: #"host_i\u0064"#),
            text.replacingOccurrences(of: "}", with: #","x":0}"#),
            text.replacingOccurrences(of: "}", with: #","host_id":"extra"}"#),
            text.replacingOccurrences(of: "}", with: ",}"),
            text.replacingOccurrences(of: #""mac""#, with: "false"),
        ] {
            XCTAssertThrowsError(try PhoneEnvelope(Data(bad.utf8)))
        }
        for i in 0..<text.utf8.count {
            XCTAssertThrowsError(try PhoneEnvelope(Data(text.utf8.prefix(i))))
        }
    }

    /// spec[verify view.remote.input-confined]
    func testInputRequiresTheOpenHandoffAndLatestPresentedFrame() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let id = UUID(), now = ContinuousClock.now
        var offer = PhoneOffer(handoff: id, origin: "https://site.example", now: now)
        XCTAssertThrowsError(try offer.begin(.poll, for: id, at: now))
        try offer.open(at: now)
        XCTAssertThrowsError(try offer.begin(.tap(x: 0, y: 0, revision: 0), for: id, at: now))
        XCTAssertThrowsError(try offer.begin(.poll, for: UUID(), at: now))
        try offer.begin(.poll, for: id, at: now)
        XCTAssertThrowsError(try offer.begin(.poll, for: id, at: now))
        try offer.finish(changed: true, at: now)
        XCTAssertEqual(offer.revision, 1)
        for command: TabCommand in [
            .tap(x: -0.1, y: 0.2, revision: 1), .tap(x: 0.2, y: 1, revision: 1),
            .tap(x: .nan, y: 0.2, revision: 1), .scroll(fraction: .infinity, revision: 1),
            .scroll(fraction: 0, revision: 1), .scroll(fraction: 0.2, revision: 9),
        ] {
            XCTAssertThrowsError(try offer.begin(command, for: id, at: now))
        }
        try offer.begin(.scroll(fraction: 0.5, revision: 1), for: id, at: now)
        try offer.finish(changed: true, at: now)
        XCTAssertThrowsError(try offer.begin(.returnToAgent(revision: 1), for: id, at: now))
        try offer.begin(.tap(x: 0.5, y: 0.5, revision: 2), for: id, at: now)
        XCTAssertThrowsError(try offer.finish(changed: true, at: now.advanced(by: .seconds(8))))
    }

    func testHeartbeatDoesNotExtendIdleOrAbsoluteLimit() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let id = UUID(), now = ContinuousClock.now
        var offer = PhoneOffer(handoff: id, origin: "https://site.example", now: now)
        XCTAssertFalse(offer.valid(at: now.advanced(by: .seconds(600))))
        try offer.open(at: now)
        XCTAssertFalse(offer.valid(at: now.advanced(by: .seconds(8))))
        for i in 0..<24 {
            let t = now.advanced(by: .seconds(i * 5))
            try offer.begin(.poll, for: id, at: t)
            try offer.finish(changed: i == 0, at: t)
        }
        XCTAssertFalse(offer.valid(at: now.advanced(by: .seconds(120))))
        for i in 24..<120 {
            let t = now.advanced(by: .seconds(i * 5 - 1))
            try offer.begin(.scroll(fraction: 1, revision: 1), for: id, at: t)
            try offer.finish(changed: false, at: t)
        }
        XCTAssertFalse(offer.valid(at: now.advanced(by: .seconds(600))))
    }

    func testOnlyHttpsOriginsWithoutUserInformationReachThePhone() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        XCTAssertEqual(PhoneOffer.origin(of: URL(string: "https://SITE.example:443/path?query#fragment")), "https://site.example")
        XCTAssertEqual(PhoneOffer.origin(of: URL(string: "https://site.example:444")), "https://site.example:444")
        for url in ["http://site.example", "https://name@site.example", "file:///tmp", "about:blank", "https://site.example:0/"] {
            XCTAssertNil(PhoneOffer.origin(of: URL(string: url)))
        }
    }

    @MainActor private final class Document {
        let channel = PhoneDocumentChannel()
        var commands: [String] = []
        var ids: [String] = []
        var onCommand: ((String, UUID) -> Void)?

        func answer(_ id: String, _ value: String) {
            channel.receive(id: id, value: value, replyHandler: record)
        }

        func record(_ data: Any?, _ error: String?) {
            guard let command = data as? [String: Any], let op = command["op"] as? String,
                  let id = command["id"] as? String, let uuid = UUID(uuidString: id) else { return }
            commands.append(op)
            ids.append(id)
            onCommand?(op, uuid)
        }

        func open(_ key: String) async throws {
            onCommand = { [weak self] op, id in
                if op == "begin" { self?.answer(id.uuidString, "ok") }
            }
            let accepted = try await channel.begin(key: key, origin: "https://site.example") {}
            XCTAssertTrue(accepted)
        }
    }

    /// spec[verify view.remote.input-confined]
    @MainActor func testLocalWatchCannotDispatchInputOrRebindThePage() async throws {
        let doc = Document()
        let channel = doc.channel
        defer { channel.disconnect() }
        channel.connected(doc.record)
        doc.onCommand = { [weak doc] op, id in
            doc?.answer(id.uuidString, op == "stop" ? "stopped" : "ok")
        }
        let accepted = try await channel.begin(key: "viewer", origin: "https://site.example", localWatch: true) {}
        XCTAssertTrue(accepted)
        let stamp = try await channel.call("stamp", key: "viewer")
        XCTAssertEqual(stamp, "ok")
        for operation in ["apply", "begin", "watch", "other"] {
            do {
                _ = try await channel.call(operation, key: "viewer")
                XCTFail("A read-only watch dispatched \(operation)")
            } catch TabLinkError.unauthorized {}
        }
        channel.stop("viewer")
        XCTAssertEqual(doc.commands, ["watch", "stamp", "stop"])
        try await doc.open("phone")
        doc.onCommand = { [weak doc] _, id in doc?.answer(id.uuidString, "ok") }
        let input = try await channel.call("apply", key: "phone")
        XCTAssertEqual(input, "ok")
        XCTAssertEqual(doc.commands, ["watch", "stamp", "stop", "begin", "apply"])
    }

    /// spec[verify view.remote.input-confined]
    @MainActor func testLateDocumentReplyCanOnlyCleanUpBeforeAFreshOffer() async throws {
        let doc = Document()
        let channel = doc.channel
        defer { channel.disconnect() }
        channel.connected(doc.record)
        try await doc.open("first")
        doc.onCommand = { op, id in
            if op == "stamp" { channel.expire(id) }
        }
        do {
            _ = try await channel.call("stamp", key: "first")
            XCTFail("A timed-out document answered")
        } catch TabLinkError.unavailable {}
        let late = try XCTUnwrap(doc.ids.last)
        doc.answer(late, "old stamp")
        XCTAssertEqual(doc.commands, ["begin", "stamp", "stop"])
        guard doc.commands.last == "stop" else { return }
        let stop = try XCTUnwrap(doc.ids.last)
        channel.expire(try XCTUnwrap(UUID(uuidString: stop)))
        doc.answer(stop, "stopped")
        try await doc.open("second")
        doc.answer(late, "old stamp")
        channel.stop("first")
        channel.stop("second")
        XCTAssertEqual(doc.commands, ["begin", "stamp", "stop", "begin", "stop"])
    }

    /// spec[verify view.browser.native-ui-suppressed]
    @MainActor func testTakeoverKeepsNativeControlsHeldUntilSentInputSettlesOrExpires() async throws {
        for expires in [false, true] {
            let doc = Document()
            let channel = doc.channel
            defer { channel.disconnect() }
            channel.connected(doc.record)
            try await doc.open("one")
            var releases = 0
            doc.onCommand = { op, _ in
                if op == "apply" {
                    channel.stop("one")
                    channel.afterInput { releases += 1 }
                }
            }
            do {
                _ = try await channel.call("apply", key: "one")
                XCTFail("A stopped request completed")
            } catch TabLinkError.expired {}
            XCTAssertEqual(releases, 0)
            let id = try XCTUnwrap(doc.ids.last)
            if expires {
                channel.expire(try XCTUnwrap(UUID(uuidString: id)))
                XCTAssertEqual(releases, 1)
            }
            doc.answer(id, "ok")
            XCTAssertEqual(releases, 1)
            XCTAssertEqual(doc.commands, ["begin", "apply", "stop"])
        }
    }

    /// spec[verify view.remote.input-confined]
    @MainActor func testReplacingDocumentMakesLateInputReceiptInert() async throws {
        let doc = Document()
        let channel = doc.channel
        defer { channel.disconnect() }
        channel.connected(doc.record)
        try await doc.open("first")
        doc.onCommand = { [weak doc] op, _ in
            if op == "apply", let doc { doc.channel.connected(doc.record) }
        }
        do {
            _ = try await channel.call("apply", key: "first")
            XCTFail("Input survived document replacement")
        } catch TabLinkError.unavailable {}
        let stale = try XCTUnwrap(doc.ids.last)
        try await doc.open("second")
        channel.expire(try XCTUnwrap(UUID(uuidString: stale)))
        doc.answer(stale, "ok")
        channel.stop("second")
        XCTAssertEqual(doc.commands, ["begin", "apply", "begin", "stop"])
    }

    @MainActor
    func testSocketHasPrivateModeRejectsBusyPathAndRecoversAfterInterruptedPeer() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let server = try PhoneSocket(home: home) { request in
            XCTAssertEqual(request.context.deviceID, "iphone")
            return request.bytes
        }
        defer { withExtendedLifetime(server) {} }
        let path = try PhoneSocket.socketPath(home)
        let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        XCTAssertThrowsError(try PhoneSocket(home: home) { _ in Data() })
        // Keep blocking socket I/O off the server's actor. Only the path crosses over.
        let reply = try await Task.detached { @Sendable [path] in
            try PhoneSharingTests.interruptThenReconnect(to: path)
        }.value
        XCTAssertEqual(reply, Data([0, 0, 0, 2, 1, 2]))
    }

    func testSocketRefusesSymlinksAndPreservesUnrelatedFiles() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let path = try PhoneSocket.socketPath(home)
        try Data([7]).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try PhoneSocket(home: home) { _ in Data() })
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data([7]))
        let alias = home.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: alias, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias.appendingPathComponent(".config"),
                                                  withDestinationURL: home.appendingPathComponent(".config"))
        XCTAssertThrowsError(try PhoneSocket.socketPath(alias))
    }

    private static func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(String(UUID().uuidString.prefix(10)))
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        return home
    }

    private static func interruptThenReconnect(to path: String) throws -> Data {
        try exchange(path, body: Data([0, 0, 0, 12, 1]))
        try exchange(path, body: Data([0, 0, 64, 1]))
        var body = Data(example.utf8)
        let length = UInt32(body.count).bigEndian
        body.insert(contentsOf: withUnsafeBytes(of: length, Array.init), at: 0)
        return try exchange(path, body: body)
    }

    @discardableResult
    private static func exchange(_ path: String, body: Data) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard path.utf8CString.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in path.utf8CString.withUnsafeBytes { bytes.copyBytes(from: $0) } }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0, body.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == body.count else {
            throw POSIXError(.EIO)
        }
        shutdown(fd, SHUT_WR)
        var bytes = [UInt8](repeating: 0, count: 20)
        var result = Data()
        while result.count < bytes.count {
            let n = read(fd, &bytes, bytes.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            result.append(contentsOf: bytes.prefix(n))
        }
        return result
    }
}
#endif
