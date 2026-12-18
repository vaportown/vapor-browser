// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if VAPOR_WATCH_PRIVATE_LAB && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport)
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import Network
import XCTest
import os
@testable import VaporBrowserUI
@testable import VaporTabLink

/// The actual Browser listener and framing, with one short-lived client
/// per request. Only generated keys and a temporary home are used.
@available(macOS 26, *)
struct LocalPairedRelay: Sendable {
    let path: String
    let context: TabContext

    @concurrent func exchange(_ packet: Data, device: String? = nil) async throws -> Data {
        try Task.checkCancellation()
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TabLinkError.unavailable }
        defer { Darwin.close(fd) }
        var limit = timeval(tv_sec: 3, tv_usec: 0), yes: Int32 = 1
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw TabLinkError.unavailable }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard path.utf8CString.count <= MemoryLayout.size(ofValue: address.sun_path)
        else { throw TabLinkError.invalid }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in path.utf8CString.withUnsafeBytes { bytes.copyBytes(from: $0) } }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0, fcntl(fd, F_SETFL, 0) == 0 else { throw TabLinkError.unavailable }
        let json = try JSONSerialization.data(withJSONObject: [
            "account_id": context.ownerID, "host_id": context.hostID, "host_device_id": context.hostDeviceID,
            "device_id": device ?? context.deviceID, "envelope": packet.base64EncodedString()
        ])
        let body = withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) } + json
        guard body.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, $0.count) }) == body.count
        else { throw TabLinkError.unavailable }
        let deadline = ContinuousClock.now + .seconds(4)
        func read(_ count: Int) throws -> Data {
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: count)
            while result.count < count {
                guard .now < deadline, !Task.isCancelled else { throw TabLinkError.expired }
                let received = Darwin.read(fd, &buffer, count - result.count)
                guard received > 0 else { throw TabLinkError.unauthorized }
                result.append(contentsOf: buffer.prefix(received))
            }
            return result
        }
        let count = try read(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...2048).contains(count) else { throw TabLinkError.invalid }
        return try read(count)
    }
}

@available(macOS 26, *)
@MainActor
final class HeldPhonePage {
    final class Window: BrowserWatchPhoneWindow {
        var permitsPhoneWatch = true
        weak var phoneWatch: BrowserWatchHold?
    }

    let window: Window
    let home: URL
    let relay: LocalPairedRelay
    let phone = P256.Signing.PrivateKey()
    let peer: TabPeer
    let page: BrowserWatchDocument
    let current = OSAllocatedUnfairLock(initialState: true)
    let signed = OSAllocatedUnfairLock(initialState: 0)
    let service: BrowserWatchPhone
    var receiver: TabWatchPairedReceiver?
    var hold: BrowserWatchHold?
    var visits = 0, reads = 0, stops = 0
    var pause = false
    var holdCaptureUntilRevoked = false
    #if VAPOR_PRIVATE_TAB_CONTROL
    var capture: UUID?
    var actions = [TabInteractionAction]()
    #endif

    init(window: Window? = nil, check: @escaping @Sendable () throws -> Void = {}) throws {
        let window = window ?? Window()
        self.window = window
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(String(UUID().uuidString.prefix(8)))
        self.home = home
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let host = P256.Signing.PrivateKey()
        let context = try TabContext(ownerID: "sample", hostID: "studio", hostDeviceID: "mac", deviceID: "phone")
        peer = try TabPeer(context: context, hostPublicKey: host.publicKey.x963Representation,
                           viewerPublicKey: phone.publicKey.x963Representation)
        relay = try LocalPairedRelay(path: PhoneSocket.socketPath(home), context: context)
        page = try BrowserWatchDocument(handoff: UUID(), document: UUID(), session: "session",
                                        task: "task", tab: "pinned", profile: "sample")
        let credential = BrowserWatchPhone.Credential(peer: peer, check: { [current] in
            XCTAssertFalse(Thread.isMainThread)
            try check()
            guard current.withLock({ $0 }) else { throw TabLinkError.unauthorized }
        }, sign: { [signed] proof in
            XCTAssertFalse(Thread.isMainThread)
            signed.withLock { $0 += 1 }
            return try host.signature(for: proof.statement).derRepresentation
        })
        service = try BrowserWatchPhone(page, window: window, credential: credential, loopback: true) { receive in
            try PhoneSocket(home: home, receive: receive)
        }
    }

    func close() {
        hold?.invalidate()
        receiver?.close()
        service.close()
        try? FileManager.default.removeItem(at: home)
    }

    func accept(input: Bool = false) throws {
        let request = service.offer
        let hold = BrowserWatchHold(selection: request.selection, origin: "https://example.invalid",
            current: { request.current() == request.selection }, stop: { [weak self] in self?.stops += 1 },
            read: { [weak self] in
                guard let self else { throw TabLinkError.expired }
                reads += 1
                if holdCaptureUntilRevoked {
                    try await wait { !self.current.withLock { $0 } }
                }
                if pause || (reads > 1 && !input) { try? await Task.sleep(for: .seconds(2)) }
                #if VAPOR_PRIVATE_TAB_CONTROL
                if input { capture = UUID() }
                #endif
                let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
                return try XCTUnwrap(context.makeImage())
            })
        self.hold = hold
        #if VAPOR_PRIVATE_TAB_CONTROL
        if input {
            try hold.installPhone(current: { [weak hold] in hold?.valid() == true },
                captureID: { [weak self] in self?.capture },
                apply: { [weak self] action, stamp, deadline in
                    guard let self, self.capture == stamp, .now < deadline else { throw TabLinkError.expired }
                    actions.append(action)
                })
        }
        #endif
        try request.accepted(hold)
    }

    func lease() async throws -> TabWatchPairedLease {
        let digest = SHA256.hash(data: Data(("vapor.browser.request.v1:" + page.handoff.uuidString).utf8))
        let route = try TabWatchPairedRoute(context: peer.context, hostKey: peer.hostPublicKey, viewerKey: peer.viewerPublicKey,
            session: "session", task: "task", request: digest.map { String(format: "%02x", $0) }.joined(), tab: nil)
        let viewer = TabWatchPairedViewer(route: route, visit: UUID(), current: { true })
        return try await viewer.open(exchange: { [relay] in try await relay.exchange($0) }, sign: { [self] in
            visits += 1
            return try phone.signature(for: $0.statement).derRepresentation
        })
    }

    func open() async throws -> TabWatchSession {
        let lease = try await lease()
        let receiver = try await TabWatchPairedReceiver(lease, localTestPort: service.localTestPort())
        self.receiver = receiver
        return try await receiver.watch(accountVisit: UUID(), createdAt: 7, width: 64, height: 48, scale: 1,
            current: { true }, accepts: { $0.document == self.page.document.uuidString && $0.tab == "pinned" },
            sign: { [self] in
                visits += 1
                return try phone.signature(for: $0.statement).derRepresentation
            })
    }

    func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            guard .now < deadline else { throw TabLinkError.expired }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@available(macOS 26, *)
@MainActor
final class WatchPairedTests: XCTestCase {
    private func nextDisplay(_ session: TabWatchSession) async throws -> TabWatchDisplay? {
        try await withThrowingTaskGroup(of: TabWatchDisplay?.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                var items = session.pictures.makeAsyncIterator()
                return await items.next()
            }
            group.addTask { try await Task.sleep(for: .seconds(3)); throw TabLinkError.expired }
            guard let result = try await group.next() else { throw TabLinkError.expired }
            return result
        }
    }

    func testTimingMessageRequiresAnAuthenticatedLateRecordOnTheHeldPhoneVisit() async throws {
        for tampered in [false, true] {
            let page = try HeldPhonePage()
            defer { page.close() }
            try page.accept()
            let offer = page.service.offer
            XCTAssertNil(offer.stopMessage?())
            let lease = try await page.lease()
            defer { lease.close() }
            let path = try lease.take(as: .phone) {}
            var writer = TabWatchPairedRecord(transport: path, browserSends: false)
            var bytes = try writer.seal(.signal, Data([1]), now: Date().addingTimeInterval(-5))
            if tampered { bytes[bytes.count - 1] ^= 1 }
            let raw = try await page.service.localTestPort()
            let connection = try NWConnection(host: "127.0.0.1", port: XCTUnwrap(NWEndpoint.Port(rawValue: raw)),
                                              using: path.parameters(loopback: true))
            defer { connection.cancel() }
            connection.start(queue: .global(qos: .userInitiated))
            connection.send(content: bytes, completion: .contentProcessed { _ in })
            try await page.wait { page.stops == 1 }
            XCTAssertEqual(offer.stopMessage?(), tampered ? nil : "Viewing stopped. Check both clocks and Wi-Fi.")
            XCTAssertTrue(page.service.closed)
            XCTAssertEqual(page.reads, 0)
        }
    }

    func testRepeatedApprovalStopsOnlyTheOriginalHold() throws {
        let page = try HeldPhonePage()
        defer { page.close() }
        try page.accept()
        let original = try XCTUnwrap(page.hold)
        XCTAssertThrowsError(try page.service.offer.accepted(original))
        XCTAssertTrue(page.service.closed)
        XCTAssertFalse(original.valid())
        page.service.close()
        XCTAssertEqual(page.stops, 1)
        XCTAssertEqual(page.reads, 0)
    }

    func testUnrelatedDocumentCannotOpenListenerOrStopItsSuccessor() throws {
        let first = try HeldPhonePage()
        defer { first.close() }
        let next = try HeldPhonePage()
        defer { next.close() }
        try next.accept()
        let replacement = try XCTUnwrap(next.hold)
        XCTAssertThrowsError(try first.service.offer.accepted(replacement))
        XCTAssertTrue(first.service.closed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.relay.path))
        XCTAssertTrue(replacement.valid())
        XCTAssertEqual(next.stops, 0)
        XCTAssertEqual(next.reads, 0)
    }

    func testLateClosePreservesTheNewVisitInTheSameWindow() throws {
        let page = try HeldPhonePage()
        defer { page.close() }
        try page.accept()
        let original = try XCTUnwrap(page.hold)
        let blocked = try HeldPhonePage(window: page.window)
        defer { blocked.close() }
        XCTAssertThrowsError(try blocked.accept())
        XCTAssertTrue(page.window.phoneWatch === original)
        XCTAssertTrue(original.valid())

        // Model a released window whose old transport has yet to close.
        page.window.phoneWatch = nil
        let next = try HeldPhonePage(window: page.window)
        defer { next.close() }
        try next.accept()
        let replacement = try XCTUnwrap(next.hold)
        page.service.close()
        original.hangUp(original.id)
        page.service.offer.stopped()
        XCTAssertEqual(page.stops, 1)
        XCTAssertTrue(page.window.phoneWatch === replacement)
        XCTAssertTrue(replacement.valid())
        XCTAssertFalse(next.service.closed)
        XCTAssertEqual(next.stops, 0)
        page.window.withdrawPhoneWatch(ifResigning: page.window)
        XCTAssertNil(next.window.phoneWatch)
        XCTAssertTrue(next.service.closed)
        XCTAssertEqual(next.stops, 1)
    }

    func testPinLossDuringCaptureSuppressesTheFirstPicture() async throws {
        let page = try HeldPhonePage()
        defer { page.close() }
        page.holdCaptureUntilRevoked = true
        try page.accept()
        let session = try await page.open()
        defer { session.close() }
        try await page.wait { page.reads == 1 }
        page.current.withLock { $0 = false }
        try await page.wait { page.service.closed && !session.active && page.stops == 1 }
        XCTAssertEqual(page.reads, 1)
        XCTAssertNil(session.reference)
        let stale = try await nextDisplay(session)
        XCTAssertNil(stale)
    }

    // spec[verify view.browser.embedded] spec[verify session.live.revocation]
    func testReadOnlyPhoneUsesAnApprovedDocumentAndEndsOnPinLoss() async throws {
        let page = try HeldPhonePage()
        defer { page.close() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: page.relay.path))
        try page.accept()
        do {
            _ = try await page.relay.exchange(Data([2, 1]), device: "other")
            XCTFail("An unrelated relay device received a reply.")
        } catch {}
        XCTAssertEqual(page.signed.withLock { $0 }, 0)
        XCTAssertEqual(page.reads, 0)
        let session = try await page.open()
        defer { session.close() }
        let first = try await nextDisplay(session)
        let display = try XCTUnwrap(first)
        let image = await display.resolve()
        XCTAssertEqual(image?.width, 64)
        XCTAssertEqual(session.reference?.document, page.page.document.uuidString)
        XCTAssertEqual(page.signed.withLock { $0 }, 3)
        XCTAssertEqual(page.visits, 2)
        page.current.withLock { $0 = false }
        try await page.wait { page.service.closed && !session.active && page.stops == 1 }
        let stale = await display.resolve()
        XCTAssertNil(stale)
        XCTAssertNil(session.reference)
    }

    func testStopWhileReadingRetiresTheExactConnection() async throws {
        let page = try HeldPhonePage()
        defer { page.close() }
        page.pause = true
        try page.accept()
        let session = try await page.open()
        defer { session.close() }
        try await page.wait { page.reads == 1 }
        page.hold?.invalidate()
        XCTAssertTrue(page.service.closed)
        try await page.wait { !session.active }
        XCTAssertNil(session.reference)
        XCTAssertEqual(page.reads, 1)
        XCTAssertThrowsError(try page.accept())
    }

    func testPairingRemovedBeforeFirstRelayReplyDoesNotPromptOrRead() async throws {
        let page = try HeldPhonePage()
        defer { page.close() }
        try page.accept()
        page.current.withLock { $0 = false }
        do {
            _ = try await page.open()
            XCTFail("An absent phone pairing opened a view.")
        } catch {}
        XCTAssertTrue(page.service.closed)
        XCTAssertEqual(page.visits, 0)
        XCTAssertEqual(page.reads, 0)
        XCTAssertEqual(page.signed.withLock { $0 }, 0)
    }

    func testWindowLossDuringCredentialCheckRejectsReplyWithoutNotification() async throws {
        let entered = OSAllocatedUnfairLock(initialState: false)
        let resume = DispatchSemaphore(value: 0)
        let page = try HeldPhonePage {
            entered.withLock { $0 = true }
            guard resume.wait(timeout: .now() + 2) == .success else {
                XCTFail("The paused credential check timed out.")
                throw TabLinkError.expired
            }
        }
        defer { page.close() }
        try page.accept()
        let opening = Task { try await page.lease() }
        defer { resume.signal(); opening.cancel() }
        try await page.wait { entered.withLock { $0 } }
        page.window.permitsPhoneWatch = false
        resume.signal()
        do {
            let lease = try await opening.value
            lease.close()
            XCTFail("A hidden source completed the relay.")
        } catch {}
        XCTAssertTrue(page.service.closed)
        page.window.permitsPhoneWatch = true
        XCTAssertNil(page.service.offer.current())
        XCTAssertEqual(page.signed.withLock { $0 }, 0)
        XCTAssertEqual(page.visits, 0)
        XCTAssertEqual(page.reads, 0)
        XCTAssertEqual(page.stops, 1)
    }
}
#endif
#endif
