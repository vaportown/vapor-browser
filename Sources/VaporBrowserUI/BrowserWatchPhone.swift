// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if os(macOS) && compiler(>=6.2) && VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
import AppKit
import CryptoKit
import Foundation
import VaporTabLink
#if canImport(VaporWatchCodec)
import VaporWatchCodec
#endif

@MainActor
protocol BrowserWatchPhoneWindow: NSObjectProtocol {
    var permitsPhoneWatch: Bool { get }
}

extension NSWindow: BrowserWatchPhoneWindow {
    var permitsPhoneWatch: Bool {
        NSApp.isActive && isKeyWindow && isOnActiveSpace && occlusionState.contains(.visible)
    }
}

/// A separate local approval covers one held document and its original
/// paired phone. No listener exists while the person reviews the offer.
// spec[ref view.browser.pin] spec[ref view.remote.biometric-presence+2]
@available(macOS 26, *)
@MainActor
final class BrowserWatchPhone {
    struct Credential: Sendable {
        let peer: TabPeer
        let check: @Sendable () throws -> Void
        let sign: TabWatchPairedHost.Sign

        @concurrent func validate() async throws {
            try Task.checkCancellation()
            try check()
            try Task.checkCancellation()
        }
    }

    let selection: BrowserWatchOffer.Selection
    private let credential: Credential
    private let window: any BrowserWatchPhoneWindow
    private var resignation: (any NSObjectProtocol)?
    private let route: TabWatchPairedRoute
    private let listen: (@escaping PhoneSocket.Receive) throws -> PhoneSocket
    private let loopback: Bool
    private weak var hold: BrowserWatchHold?
    private var host: TabWatchPairedHost?
    private var socket: PhoneSocket?
    private var sender: TabWatchPairedSender?
    private let encoder = TabWatchEncoder()
    private var monitor, publication: Task<Void, Never>?
    private var pending = false
    private(set) var closed = false

    init(_ page: BrowserWatchDocument, window: any BrowserWatchPhoneWindow, credential: Credential, loopback: Bool = false,
         listen: @escaping (@escaping PhoneSocket.Receive) throws -> PhoneSocket) throws {
        let peer = credential.peer
        let session = String(decoding: page.session, as: UTF8.self)
        let task = String(decoding: page.task, as: UTF8.self)
        let tab = String(decoding: page.tab, as: UTF8.self)
        let request = SHA256.hash(data: Data(("vapor.browser.request.v1:" + page.handoff.uuidString).utf8))
            .map { String(format: "%02x", $0) }.joined()
        route = try TabWatchPairedRoute(context: peer.context, hostKey: peer.hostPublicKey,
            viewerKey: peer.viewerPublicKey, session: session, task: task, request: request, tab: tab)
        // This UUID identifies the local review. The phone supplies a
        // separate signed visit after authenticating that exact handoff.
        selection = try BrowserWatchOffer.Selection(viewer: .init(peer: peer, device: .iPhone), visit: UUID(),
            handoff: page.handoff, document: page.document, session: session, task: task, tab: tab,
            profile: String(decoding: page.profile, as: UTF8.self))
        self.credential = credential
        self.window = window
        self.listen = listen
        self.loopback = loopback
    }

    isolated deinit { close() }

    /// A Space or visibility change can precede its notification. Consume
    /// the visit on the first failed check, even during a suspended reply.
    var sourceCurrent: Bool {
        guard !closed, window.permitsPhoneWatch else { close(); return false }
        return true
    }

    var offer: BrowserWatchOffer {
        BrowserWatchOffer(selection: selection, current: { [self] in sourceCurrent ? selection : nil },
            accepted: { [self] hold in try start(hold) }, stopped: { [self] in close() },
            stopMessage: { [self] in
                guard sender?.issue == .clockOrTransitDelay else { return nil }
                return "Viewing stopped. Check both clocks and Wi-Fi."
            })
    }

    private func start(_ hold: BrowserWatchHold) throws {
        guard sourceCurrent, host == nil, self.hold == nil, hold.selection == selection, hold.valid()
        else {
            // A repeated approval consumes only this service's own
            // document. Never hang up an unrelated replacement hold.
            close()
            throw TabLinkError.unauthorized
        }
        self.hold = hold
        do {
            // A second Browser window can become key without deactivating
            // the app or covering this tab. A quick return cannot revive it.
            resignation = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
            try hold.attachPhone(self)
            #if VAPOR_PRIVATE_TAB_CONTROL
            let selected = hold.phoneInputApproved ? route.allowingTapAndScroll() : route
            #else
            let selected = route
            #endif
            let host = try TabWatchPairedHost(peer: credential.peer, route: selected,
                current: { [weak self, weak hold] in self?.sourceCurrent == true && hold?.valid() == true },
                sign: credential.sign)
            self.host = host
            socket = try listen { [weak self] request in
                guard let self else { throw TabLinkError.expired }
                return try await receive(request)
            }
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                    guard let self else { return }
                    guard sourceCurrent, host.live, sender?.live != false else { close(); return }
                }
            }
        } catch { close(); throw error }
    }

    /// The local socket forwards an opaque packet. Its same-user peer and
    /// claimed routing fields never stand in for the phone's proof.
    private func receive(_ request: PhoneEnvelope) async throws -> Data {
        guard request.context == credential.peer.context, !pending, sourceCurrent,
              let host, host.live, let hold, hold.valid() else { throw TabLinkError.unauthorized }
        pending = true
        defer { pending = false }
        try await validate()
        let response = try await host.reply(to: request.bytes, from: request.context)
        try await validate()
        guard sourceCurrent, host.live, hold.valid() else { throw TabLinkError.expired }
        if host.ready {
            do {
                let sender = try TabWatchPairedSender(host.takeLease(), loopback: loopback)
                self.sender = sender
                publication = Task { [weak self, weak hold] in
                    guard let self, let hold, sourceCurrent, !Task.isCancelled else { sender.close(); return }
                    do { try await hold.servePhone(self, sender: sender, sign: credential.sign, encoder: encoder) }
                    catch { close() }
                }
            } catch { close(); throw error }
        }
        guard sourceCurrent, host.live, hold.valid() else { throw TabLinkError.expired }
        return response
    }

    func validate() async throws {
        do {
            guard sourceCurrent, host?.live == true else { throw TabLinkError.expired }
            try await credential.validate()
            guard sourceCurrent, host?.live == true else { throw TabLinkError.expired }
        } catch { close(); throw error }
    }

    func localTestPort() async throws -> UInt16 {
        guard loopback, sourceCurrent, let sender else { throw TabLinkError.expired }
        return try await sender.localTestPort()
    }

    func close() {
        guard !closed else { return }
        closed = true
        if let resignation { NotificationCenter.default.removeObserver(resignation) }
        resignation = nil
        monitor?.cancel()
        publication?.cancel()
        socket = nil
        encoder.close()
        sender?.close()
        host?.close()
        if let hold { hold.hangUp(hold.id) }
    }
}
#endif
