// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if VAPOR_WATCH_PRIVATE_LAB && canImport(VaporWatchTransport)
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import XCTest
import os
@testable import VaporBrowserRemoteView
@testable import VaporBrowserUI
@testable import VaporTabLink
@testable import VaporUI
import VaporMacCore
#if canImport(VaporWatchCodec)
import VaporWatchCodec
#endif

/// Disposable keys, an in-memory color patch and two connected loopback
/// sockets. No browser window, capture, network service or user profile.
// spec[ref view.browser.embedded] spec[ref session.live.revocation]
@MainActor
final class WatchDocumentTests: XCTestCase {
    private func connected() throws -> (TabWatchSocket, Int32) {
        func address(_ fd: Int32) throws -> sockaddr_in {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
            var size = socklen_t(address.sin_len)
            let ok = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
                }
            }
            guard ok else { throw TabLinkError.unavailable }
            return address
        }
        func connect(_ fd: Int32, _ address: sockaddr_in) throws {
            let ok = withUnsafePointer(to: address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(address.sin_len)) == 0
                }
            }
            guard ok else { throw TabLinkError.unavailable }
        }
        var left = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var right = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        defer {
            if left >= 0 { Darwin.close(left) }
            if right >= 0 { Darwin.close(right) }
        }
        let view = try address(left), host = try address(right)
        try connect(left, host)
        try connect(right, view)
        let fd = left
        left = -1
        let socket = try TabWatchSocket(transferring: fd, host: false)
        defer { right = -1 }
        return (socket, right)
    }

    static func patch(_ white: Bool) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 320, height: 192, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: white ? 1 : 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 192))
        return try XCTUnwrap(context.makeImage())
    }

    #if canImport(VaporWatchCodec)
    // spec[ref session.live.revocation]
    func testPackagedCodecRequiresContinuousAuthorization() async throws {
        let picture = try Self.patch(false)
        let encoder = TabWatchEncoder()
        defer { encoder.close() }
        let key = try await encoder.encode(picture, current: { true })
        XCTAssertNotNil(try TabVideoAccessUnit(key).parameters)
        let checks = OSAllocatedUnfairLock(initialState: 0)
        do {
            _ = try await encoder.encode(picture) {
                checks.withLock { count in count += 1; return count == 1 }
            }
            XCTFail("Encoded after local withdrawal.")
        } catch {}
        XCTAssertEqual(checks.withLock { $0 }, 2)
        do {
            _ = try await encoder.encode(picture, current: { true })
            XCTFail("A later picture reopened a revoked encoder.")
        } catch {}
    }
    #endif

    private func white(_ image: CGImage) throws -> Bool {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try XCTUnwrap(context.data).load(as: UInt8.self) > 200
    }

    func next(_ session: TabWatchSession) async throws -> TabWatchDisplay {
        try await withThrowingTaskGroup(of: TabWatchDisplay.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                var items = session.pictures.makeAsyncIterator()
                guard let picture = await items.next() else { throw TabLinkError.unavailable }
                return picture
            }
            group.addTask {
                try await Task.sleep(for: .seconds(4))
                throw TabLinkError.expired
            }
            guard let picture = try await group.next() else { throw TabLinkError.expired }
            return picture
        }
    }

    func testApprovedDocumentSendsOnlyAuthenticatedPicturesAndStopsLocally() async throws {
        let host = P256.Signing.PrivateKey(), viewer = P256.Signing.PrivateKey()
        let pairing = try TabPeer(context: TabContext(ownerID: "owner", hostID: "home", hostDeviceID: "mac", deviceID: "paired-mac"),
                                  hostPublicKey: host.publicKey.x963Representation,
                                  viewerPublicKey: viewer.publicKey.x963Representation)
        let visit = UUID(), handoff = UUID(), document = UUID(), origin = "https://studio.example"
        let selected = try BrowserWatchOffer.Selection(viewer: .init(peer: pairing, device: .mac), visit: visit,
            handoff: handoff, document: document, session: "s7", task: "task7", tab: "t7", profile: "fixture")
        let request = SHA256.hash(data: Data(("vapor.browser.request.v1:" + handoff.uuidString).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let pin = try TabWatchVisit.Selection(accountVisit: UUID(), visit: visit, peer: pairing, owner: "owner",
                                              host: "home", session: "s7", task: "task7", createdAt: 7,
                                              tab: "t7", request: request)
        let active = OSAllocatedUnfairLock<TabWatchVisit.Selection?>(initialState: pin)
        var reads = 0, stops = 0, encoded = 0
        let hold = BrowserWatchHold(selection: selected, origin: origin, current: { true }, stop: { stops += 1 }, read: {
            reads += 1
            if reads > 2 { try await Task.sleep(for: .seconds(2)) }
            return try Self.patch(reads > 1)
        })
        defer { hold.invalidate() }
        let encoder = try RemoteViewEncoder(width: 320, height: 192)
        let (socket, fd) = try connected()
        let publisher = try hold.publish(transferring: fd, sign: { try host.signature(for: $0).derRepresentation },
                                        encode: { image in
            let unit = try encoder.encodeAccessUnit(SnapshotFrameSource.pixelBuffer(from: image), forceKeyframe: encoded == 0)
            encoded += 1
            return unit.annexB
        })
        XCTAssertEqual(reads, 0)
        let session = try await publisher.connect(pin, current: { active.withLock { $0 } }, socket: socket,
                                                  viewport: .init(width: 320, height: 192, scale: 1)) {
            XCTAssertEqual(reads, 0)
            return try viewer.signature(for: $0).derRepresentation
        }
        defer { session.close() }
        XCTAssertEqual(session.reference?.document, document.uuidString)
        XCTAssertEqual(session.reference?.request, request)
        XCTAssertEqual(session.reference?.origin, origin)
        let panel = TabWatchPresentation(visit: visit, origin: origin, watchID: session.watchID,
                                        current: { active.withLock { $0 == pin } && session.reference != nil })
        for expected in [false, true] {
            let display = try await next(session)
            await panel.present(display)
            let pixels = panel.image
            XCTAssertEqual(try white(XCTUnwrap(pixels)), expected)
        }
        hold.hangUp(UUID())
        XCTAssertNotNil(session.reference)
        hold.hangUp(hold.id)
        XCTAssertNil(session.reference)
        XCTAssertNil(socket.binding)
        XCTAssertNil(panel.image)
        hold.hangUp(hold.id)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(encoded, 2)
    }

    private final class Visit {
        var pin = "t7"
        var pid: UInt32 = 17
        var reads = 0, encoded = 0, signatures = 0, stops = 0
        var showWhite = false
        var hold: BrowserWatchHold?
        var session: TabWatchSession?
        var socket: TabWatchSocket?
        let handoff = UUID(), document = UUID(), account = UUID()
        var request: String {
            SHA256.hash(data: Data(("vapor.browser.request.v1:" + handoff.uuidString).utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        var row: TaskRecord {
            TaskRecord(id: "task7", prompt: "", title: "Report", provider: .codex, cwd: "/sample", project: "reports",
                rexSession: "", sessionId: "s7", pid: pid, state: .working, headline: "", createdAtSecs: 7,
                updatedAtSecs: 9, hostId: "home", attention: .init(kind: .question, message: "Open Browser", sinceSecs: 9),
                facets: ["vapor.browser": .object(["kind": .string("handoff"), "count": .int(1),
                    "request_id": .string(request), "primary": .bool(true), "shared": .bool(true)])])
        }
    }

    private func foreground(_ state: Visit, request: BrowserWatchRequest,
                            current: @escaping BrowserWatchProvider.Current) async throws -> BrowserWatch {
        guard current(), let tab = request.tab else { throw TabLinkError.unauthorized }
        let host = P256.Signing.PrivateKey(), viewer = P256.Signing.PrivateKey()
        let pairing = try TabPeer(context: TabContext(ownerID: "owner", hostID: "home", hostDeviceID: "mac", deviceID: "paired-mac"),
                                  hostPublicKey: host.publicKey.x963Representation,
                                  viewerPublicKey: viewer.publicKey.x963Representation)
        let selected = try BrowserWatchOffer.Selection(viewer: .init(peer: pairing, device: .mac), visit: request.visit,
            handoff: state.handoff, document: state.document, session: "s7", task: "task7", tab: "t7", profile: "fixture")
        let pin = try TabWatchVisit.Selection(accountVisit: request.account, visit: request.visit, peer: pairing, owner: "owner",
                                              host: request.host, session: request.session, task: request.task,
                                              createdAt: request.created, tab: tab, request: request.request)
        let hold = BrowserWatchHold(selection: selected, origin: "https://studio.example", current: { true },
            stop: { [weak state] in state?.stops += 1 }, read: { [weak state] in
                guard let state else { throw TabLinkError.expired }
                state.reads += 1
                let until = ContinuousClock.now + .seconds(2)
                while state.reads > 1 && (!state.showWhite || state.reads > 2) && .now < until {
                    try await Task.sleep(for: .milliseconds(10))
                }
                return try Self.patch(state.reads > 1)
            })
        state.hold = hold
        let encoder = try RemoteViewEncoder(width: 320, height: 192)
        let (socket, fd) = try connected()
        state.socket = socket
        let publisher = try hold.publish(transferring: fd, sign: { try host.signature(for: $0).derRepresentation },
                                        encode: { [weak state] image in
            guard let state else { throw TabLinkError.expired }
            let unit = try encoder.encodeAccessUnit(SnapshotFrameSource.pixelBuffer(from: image), forceKeyframe: state.encoded == 0)
            state.encoded += 1
            return unit.annexB
        })
        let session = try await publisher.connect(pin, current: { pin }, socket: socket,
                                                  viewport: .init(width: 320, height: 192, scale: 1)) { message in
            guard current() else { throw TabLinkError.expired }
            state.signatures += 1
            return try viewer.signature(for: message).derRepresentation
        }
        state.session = session
        return BrowserWatch(session: session, current: current)
    }

    private func until(_ predicate: @MainActor () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while try !predicate() {
            guard .now < deadline else { throw TabLinkError.expired }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testActualSlotShowsHeldDocumentAndFencesChangedPinOrProcess() async throws {
        for change in ["pin", "process", "hangup"] {
            let state = Visit()
            let slot = BrowserWatchSlot()
            let row = state.row, original = state.pin
            let current: BrowserWatchProvider.Current = { [weak state] in
                guard let state else { return false }
                return state.pin == original && BrowserWatch.stillSelected(state.row, original: row)
            }
            let provider = BrowserWatchProvider(offersPin: { _, _, candidate in candidate == original }) {
                [self] request, check in
                try await foreground(state, request: request, current: check)
            }
            slot.begin(provider, row: row, account: state.account, tab: nil, pinned: "other", current: current)
            XCTAssertNil(slot.opening)
            XCTAssertNil(state.hold)
            slot.begin(provider, row: row, account: state.account, tab: nil, pinned: original, current: current)
            defer { slot.stop(); state.hold?.invalidate() }
            try await until { slot.opening == nil }
            let watch = try XCTUnwrap(slot.watch)
            let session = try XCTUnwrap(state.session)
            let hold = try XCTUnwrap(state.hold)
            XCTAssertTrue(slot.viewing)
            XCTAssertEqual(state.signatures, 1)
            XCTAssertTrue(watch.matches(row, account: state.account, pinned: original))
            XCTAssertFalse(watch.matches(row, account: state.account, pinned: "other"))
            XCTAssertFalse(watch.matches(row, account: UUID(), pinned: original))
            XCTAssertEqual(session.heldTab?.documentId, state.document.uuidString)
            XCTAssertEqual(session.heldTab?.profile, "fixture")
            XCTAssertEqual(session.heldTab?.canPreview, false)
            XCTAssertEqual(session.heldTab?.canPick, false)
            XCTAssertNil(session.heldTab?.selection)
            let stream = Task { await watch.follow() }
            defer { stream.cancel() }
            try await until { watch.presentation.image != nil }
            XCTAssertFalse(try white(XCTUnwrap(watch.presentation.image)))
            state.showWhite = true
            try await until {
                guard let pixels = watch.presentation.image else { return false }
                return try self.white(pixels)
            }
            XCTAssertEqual(state.encoded, 2)
            hold.hangUp(UUID())
            XCTAssertTrue(slot.viewing)
            switch change {
            case "pin": state.pin = "other"
            case "process": state.pid = 18
            default: hold.hangUp(hold.id)
            }
            XCTAssertFalse(slot.viewing)
            XCTAssertNil(watch.presentation.image)
            XCTAssertFalse(watch.matches(state.row, account: state.account, pinned: state.pin))
            slot.stop()
            XCTAssertNil(session.heldTab)
            XCTAssertNil(state.socket?.binding)
            try await until { state.stops == 1 && watch.closed }
            XCTAssertEqual(state.encoded, 2)
        }
    }

    func testWrongPinCannotCausePresenceOrRead() async throws {
        let state = Visit()
        let slot = BrowserWatchSlot()
        let provider = BrowserWatchProvider(offersPin: { _, _, _ in true }) { [self] request, check in
            try await foreground(state, request: request, current: check)
        }
        slot.begin(provider, row: state.row, account: state.account, tab: nil, pinned: "other", current: { true })
        defer { slot.stop(); state.hold?.invalidate() }
        try await until { slot.failed }
        XCTAssertFalse(slot.viewing)
        XCTAssertNil(state.session)
        XCTAssertEqual(state.signatures, 0)
        XCTAssertEqual(state.reads, 0)
        XCTAssertNil(state.socket?.binding)
        try await until { state.stops == 1 }
    }

    private func newHold(_ state: Visit) throws -> BrowserWatchHold {
        let context = try TabContext(ownerID: "owner", hostID: "home", hostDeviceID: "mac", deviceID: "paired-mac")
        let peer = try TabPeer(context: context,
                               hostPublicKey: P256.Signing.PrivateKey().publicKey.x963Representation,
                               viewerPublicKey: P256.Signing.PrivateKey().publicKey.x963Representation)
        let selected = try BrowserWatchOffer.Selection(viewer: .init(peer: peer, device: .mac), visit: UUID(),
            handoff: state.handoff, document: state.document, session: "s7", task: "task7", tab: "t7", profile: "fixture")
        return BrowserWatchHold(selection: selected, origin: "https://studio.example",
            current: { state.pin == "t7" }, stop: { state.stops += 1 }, read: {
                XCTFail("Unexpected read")
                throw TabLinkError.unauthorized
            })
    }

    private func publish(_ hold: BrowserWatchHold, _ fd: Int32) throws -> TabWatchPublisher {
        try hold.publish(transferring: fd, sign: { _ in
            XCTFail("Unexpected signature")
            throw TabLinkError.unauthorized
        }, encode: { _ in
            XCTFail("Unexpected encode")
            throw TabLinkError.unauthorized
        })
    }

    func testStaleAndFailedPublicationConsumeOneApprovalEach() throws {
        for stale in [true, false] {
            let state = Visit()
            let hold = try newHold(state)
            if stale { state.pin = "other" }
            let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            XCTAssertGreaterThanOrEqual(fd, 0)
            // Either the pin changed, or the transferred socket lacks a connected peer.
            XCTAssertThrowsError(try publish(hold, fd))
            XCTAssertFalse(hold.valid())
            hold.hangUp(hold.id)
            XCTAssertEqual(state.stops, 1)
        }
    }

    func testDuplicatePublicationClosesOnlyItsOriginalWatch() async throws {
        let state = Visit()
        let slot = BrowserWatchSlot()
        let provider = BrowserWatchProvider(offersPin: { _, _, _ in true }) { [self] request, check in
            try await foreground(state, request: request, current: check)
        }
        slot.begin(provider, row: state.row, account: state.account, tab: nil, pinned: state.pin, current: { true })
        defer { slot.stop(); state.hold?.invalidate() }
        try await until { slot.opening == nil }
        XCTAssertTrue(slot.viewing)
        let old = try XCTUnwrap(state.hold)
        let (other, fd) = try connected()
        defer { other.close() }
        XCTAssertThrowsError(try publish(old, fd))
        XCTAssertEqual(state.stops, 1)
        XCTAssertFalse(slot.viewing)
        XCTAssertNil(state.socket?.binding)
        XCTAssertNil(state.session?.reference)
        let successor = try newHold(state)
        defer { successor.invalidate() }
        old.hangUp(old.id)
        successor.hangUp(old.id)
        XCTAssertTrue(successor.valid())
        XCTAssertEqual(state.stops, 1)
        successor.hangUp(successor.id)
        XCTAssertEqual(state.stops, 2)
    }
}
#endif
#endif
