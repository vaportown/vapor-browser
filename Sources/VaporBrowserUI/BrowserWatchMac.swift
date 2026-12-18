// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if os(macOS) && compiler(>=6.2) && canImport(VaporWatchTransport) && VAPOR_BROWSER_PRIVATE_WATCH
import AppKit
import CryptoKit
import VaporTabLink
#if VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchCodec)
import VaporWatchCodec
#endif

@available(macOS 26, *)
extension PhoneServices {
    package static func watchOnMac(_ page: BrowserWatchDocument) -> Self {
        var services = live
        services.mac = BrowserWatchMac(page)
        return services
    }
}

/// The local handoff is the only addressable document. Browser identifies
/// the signed viewer independently before asking for consent. The listener
/// is created only after the person approves that exact document.
// spec[ref view.browser.pin] spec[ref view.browser.embedded]
@MainActor
private final class BrowserWatchMac: BrowserWatchMacService {
    let page: BrowserWatchDocument
    private enum Phase { case initial, selecting, selected, opening, waiting, connected, publishing, closed }
    private var phase = Phase.initial
    private var process: TabWatchProcess?
    private var listener: TabWatchMacOffer?
    private var host: TabWatchMacHost?
    private let encoder = TabWatchEncoder()
    private var handshake: Task<Void, Never>?

    #if VAPOR_PRIVATE_TAB_CONTROL
    private var allowTapAndScroll = false

    func chooseTapAndScroll() throws {
        guard phase == .selected, !allowTapAndScroll else { throw TabLinkError.unauthorized }
        allowTapAndScroll = true
    }

    func takeTapAndScrollSigner() throws -> TabInteractionHost.Signer {
        guard phase == .publishing, allowTapAndScroll, let host, host.live else { throw TabLinkError.expired }
        allowTapAndScroll = false
        return { [host] request in try host.approveTapAndScroll(request) }
    }
    #endif

    init(_ page: BrowserWatchDocument) { self.page = page }

    var ready: Bool { phase == .waiting || phase == .connected || phase == .publishing }

    private static func receiver(_ process: TabWatchProcess) -> BrowserWatchFocus.Receiver {
        .init(pid: process.pid, identity: process.identity, verify: { process.stillValid() })
    }

    func receiver() async throws -> BrowserWatchFocus.Receiver {
        guard phase == .initial else { throw TabLinkError.expired }
        phase = .selecting
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "town.vapor.mac")
        guard apps.count == 1, let app = apps.first, !app.isTerminated else { throw TabLinkError.unavailable }
        let pid = app.processIdentifier
        let candidate = try await Task.detached { try TabWatchProcess.receiver(pid: pid) }.value
        guard phase == .selecting, !Task.isCancelled, !app.isTerminated else { throw TabLinkError.expired }
        process = candidate
        phase = .selected
        return Self.receiver(candidate)
    }

    @concurrent private static func open(_ page: BrowserWatchDocument,
                                         for process: TabWatchProcess, actions: Bool) async throws -> TabWatchMacOffer {
        try Task.checkCancellation()
        let request = SHA256.hash(data: Data(("vapor.browser.request.v1:" + page.handoff.uuidString).utf8))
        let session = String(decoding: page.session, as: UTF8.self)
        let task = String(decoding: page.task, as: UTF8.self)
        let tab = String(decoding: page.tab, as: UTF8.self)
        let digest = request.map { String(format: "%02x", $0) }.joined()
        #if VAPOR_PRIVATE_TAB_CONTROL
        return try TabWatchMacOffer(receiver: process, session: session, task: task, tab: tab, request: digest,
                                    allowTapAndScroll: actions)
        #else
        guard !actions else { throw TabLinkError.unauthorized }
        return try TabWatchMacOffer(receiver: process, session: session, task: task, tab: tab, request: digest)
        #endif
    }

    func wait() async throws -> (BrowserWatchFocus.Receiver, BrowserWatchOffer) {
        guard phase == .selected, let process else { throw TabLinkError.expired }
        phase = .opening
        do {
            #if VAPOR_PRIVATE_TAB_CONTROL
            let actions = allowTapAndScroll
            #else
            let actions = false
            #endif
            let offer = try await Self.open(page, for: process, actions: actions)
            defer { offer.close(); listener = nil }
            guard phase == .opening, !Task.isCancelled else { throw TabLinkError.expired }
            listener = offer
            phase = .waiting
            let approved = try await offer.wait()
            guard phase == .waiting, !Task.isCancelled, approved.receiver == process else {
                approved.close()
                throw TabLinkError.unauthorized
            }
            host = approved
            phase = .connected
            let selected = try BrowserWatchOffer.Selection(viewer: .init(peer: approved.peer, device: .mac),
                visit: approved.visit, handoff: page.handoff, document: page.document,
                session: String(decoding: page.session, as: UTF8.self), task: String(decoding: page.task, as: UTF8.self),
                tab: String(decoding: page.tab, as: UTF8.self), profile: String(decoding: page.profile, as: UTF8.self))
            let request = BrowserWatchOffer(selection: selected, current: { [weak self, weak approved] in
                guard let self, let approved, host === approved, phase == .connected || phase == .publishing
                else { return nil }
                return selected
            }, accepted: { [weak self] hold in
                guard let self, hold.selection == selected else { throw TabLinkError.unauthorized }
                try start(hold)
            }, stopped: { [weak self] in self?.close() })
            return (Self.receiver(approved.receiver), request)
        } catch {
            close()
            throw error
        }
    }

    private func start(_ hold: BrowserWatchHold) throws {
        guard phase == .connected, let host, hold.valid() else { throw TabLinkError.expired }
        phase = .publishing
        handshake = Task { [weak hold, encoder] in
            guard let hold, hold.valid(), !Task.isCancelled else { return }
            do {
                try await hold.serve(transferring: host.takeConnection(), peer: host.peer, visit: host.visit,
                    sign: host.sign, live: { host.live }, encoder: encoder)
            } catch { hold.hangUp(hold.id) }
        }
    }

    func close() {
        guard phase != .closed else { return }
        phase = .closed
        encoder.close()
        host?.close()
        host = nil
        listener?.close()
        listener = nil
        handshake?.cancel()
        handshake = nil
        process = nil
    }
}
#endif
