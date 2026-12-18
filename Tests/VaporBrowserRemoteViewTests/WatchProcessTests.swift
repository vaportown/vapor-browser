// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if VAPOR_WATCH_PRIVATE_LAB && canImport(VaporWatchTransport)
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
@testable import VaporTabLink

/// The fixture supplies a connected stream, synthetic process identities and
/// ephemeral software keys. No external process is selected or authorized.
// spec[ref view.browser.embedded] spec[ref session.live.revocation]
private enum ProcessFixture {
    static let handoff = UUID(uuidString: "3E2D349C-E760-407B-8756-49B2FD9AC001")!
    static let document = UUID(uuidString: "24D03331-FE05-4409-B248-7E09F16F054F")!
    static let origin = "https://studio.example"
    static let request = SHA256.hash(data: Data(("vapor.browser.request.v1:" + handoff.uuidString).utf8))
        .map { String(format: "%02x", $0) }.joined()

    static func route(browser: pid_t, viewer: pid_t, tab: String?) throws -> TabWatchMacBinding {
        try TabWatchMacBinding(receiver: Data("viewer-\(viewer)".utf8), browser: Data("browser-\(browser)".utf8),
                               session: "s7", task: "task7", tab: tab, request: request)
    }

    @MainActor static func until(_ predicate: @MainActor () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while try !predicate() {
            guard .now < deadline else { throw TabLinkError.expired }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

#if VAPOR_WATCH_VIEWER_PROCESS
@testable import VaporUI

@main private enum WatchViewer {
    @MainActor static func main() async {
        alarm(22)
        do { try await watch() }
        catch {
            FileHandle.standardError.write(Data("Watch viewer rejected the fixture: \(error)\n".utf8))
            exit(1)
        }
    }

    @MainActor private static func watch() async throws {
        let wire = try TabWatchControl(transferring: STDIN_FILENO)
        defer { wire.close() }
        let viewer = P256.Signing.PrivateKey()
        let route = try ProcessFixture.route(browser: getppid(), viewer: getpid(), tab: nil)
        let pins = try await route.exchange(on: wire, visit: UUID(), host: "home",
            viewerKey: viewer.publicKey.x963Representation, by: .now + .seconds(5))
        guard pins.tab == "t7" else { throw TabLinkError.unauthorized }
        let session = try await TabWatchClient.connect(transferring: wire.handOff(), peer: pins.peer,
            accountVisit: UUID(), visit: pins.visit, owner: pins.peer.context.ownerID, host: "home",
            session: "s7", task: "task7", createdAt: 7, tab: pins.tab, request: ProcessFixture.request,
            width: 320, height: 192, scale: 1, current: { true }) { statement in
            try TabWatchMacProof.presence(statement, for: pins)
            return try viewer.signature(for: statement).derRepresentation
        }
        defer { session.close() }
        guard session.reference?.document == ProcessFixture.document.uuidString,
              session.reference?.origin == ProcessFixture.origin else { throw TabLinkError.unauthorized }
        let panel = BrowserWatch(session: session, current: { true })
        let follow = Task { await panel.follow() }
        defer { follow.cancel(); panel.stop() }
        for step: UInt8 in [1, 2] {
            try await ProcessFixture.until {
                guard let image = panel.presentation.image else { return false }
                guard image.width == 320, image.height == 192, panel.live,
                      let sample = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                else { throw TabLinkError.invalid }
                sample.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                guard let gray = sample.data?.load(as: UInt8.self) else { throw TabLinkError.invalid }
                return step == 1 ? gray < 30 : gray > 225
            }
            // The parent releases the next color only after display.
            try FileHandle.standardOutput.write(contentsOf: Data([step]))
        }
        try await ProcessFixture.until { !session.active && session.reference == nil && panel.closed }
        guard panel.presentation.image == nil else { throw TabLinkError.invalid }
    }
}
#else
import XCTest
import os
@testable import VaporBrowserUI
#if canImport(VaporWatchCodec)
import VaporWatchCodec
#endif

extension WatchDocumentTests {
    func testSeparateViewerDisplaysBothColorsAndWithdrawsOnLocalStop() async throws {
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw TabLinkError.unavailable }
        let input = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        let wire = try TabWatchControl(transferring: pair[0])
        defer { wire.close() }
        let child = Process(), replies = Pipe()
        let status = replies.fileHandleForReading.fileDescriptor
        guard fcntl(status, F_SETFL, O_NONBLOCK) == 0 else { throw TabLinkError.unavailable }
        child.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("private-watch-viewer")
        child.standardInput = input
        child.standardOutput = replies
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        try input.close()
        let host = P256.Signing.PrivateKey()
        let route = try ProcessFixture.route(browser: getpid(), viewer: child.processIdentifier, tab: "t7")
        let pins = try await route.reply(on: wire, hostKey: host.publicKey.x963Representation, by: .now + .seconds(5))
        let selected = try BrowserWatchOffer.Selection(viewer: .init(peer: pins.peer, device: .mac),
            visit: pins.visit, handoff: ProcessFixture.handoff, document: ProcessFixture.document,
            session: "s7", task: "task7", tab: "t7", profile: "fixture")
        let proof = OSAllocatedUnfairLock(initialState: TabWatchMacProof.invitation)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        var stops = 0, displayed: UInt8 = 0
        let encoder = TabWatchEncoder()
        let hold = BrowserWatchHold(selection: selected, origin: ProcessFixture.origin, current: { true }, stop: {
            encoder.close()
            wire.close()
            stops += 1
        }, read: {
            let count = reads.withLock { $0 += 1; return $0 }
            if count > 1 { try await ProcessFixture.until { Int(displayed) >= count - 1 } }
            return try Self.patch(count > 1)
        })
        defer { hold.hangUp(hold.id) }
        try await hold.serve(transferring: wire.handOff(), peer: pins.peer, visit: pins.visit, sign: { statement in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(reads.withLock { $0 }, 0)
            try proof.withLock { try $0.authorize(statement, for: pins) }
            return try host.signature(for: statement).derRepresentation
        }, live: { wire.live }, encoder: encoder)
        for step: UInt8 in [1, 2] {
            try await ProcessFixture.until {
                var byte: UInt8 = 0
                let count = Darwin.read(status, &byte, 1)
                if count < 0 && errno == EWOULDBLOCK { return false }
                guard count == 1, byte == step else { throw TabLinkError.invalid }
                displayed = byte
                return true
            }
        }
        hold.hangUp(hold.id)
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(wire.live)
        try await ProcessFixture.until { !child.isRunning }
        XCTAssertEqual(child.terminationStatus, 0)
        XCTAssertEqual(stops, 1)
    }
}
#endif
#endif
#endif
