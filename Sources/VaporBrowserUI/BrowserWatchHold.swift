// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import AppKit
import Darwin
import VaporTabLink
#if VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchCodec)
import VaporWatchCodec
#endif

/// Private snapshot from the Browser's own active, persistent handoff.
/// It is never listed by the generic tab API while the phone holds the tab.
// spec[ref view.browser.pin]
package struct BrowserWatchDocument: Equatable, Sendable {
    let handoff, document: UUID
    let session, task, tab, profile: Data

    package init(handoff: UUID, document: UUID, session: String, task: String, tab: String, profile: String) throws {
        for (value, limit) in [(session, 64), (task, 256), (tab, 64), (profile, 128)] {
            guard (1...limit).contains(value.utf8.count), value != "*",
                  value.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw TabLinkError.invalid }
        }
        self.handoff = handoff
        self.document = document
        self.session = Data(session.utf8)
        self.task = Data(task.utf8)
        self.tab = Data(tab.utf8)
        self.profile = Data(profile.utf8)
    }
}

/// The saved pairing supplies the device type. A request cannot choose
/// how the review identifies its recipient.
struct BrowserWatchViewer: Equatable, Sendable {
    enum Device: String, Sendable {
        case iPhone = "iPhone"
        case mac = "Mac"

        var title: String { "Let your paired \(rawValue) watch?" }

        func detail(_ origin: String) -> String {
            "Your paired \(rawValue) can see \(origin) for up to two minutes. It can’t tap, scroll, or type. "
                + "Choose Stop sharing in this window to end the visit."
        }

        func status(_ origin: String) -> String { "Read-only on \(rawValue) · \(origin)" }
    }

    let peer: TabPeer
    let device: Device
}

/// The handoff owner supplies this immutable selection, then independently
/// rechecks it on each use. Only a local review can issue a hold.
// spec[ref view.browser.pin]
@MainActor
struct BrowserWatchOffer {
    struct Selection: Equatable {
        let viewer: BrowserWatchViewer
        let visit: UUID
        let page: BrowserWatchDocument
        var document: UUID { page.document }

        init(viewer: BrowserWatchViewer, visit: UUID, handoff: UUID, document: UUID, session: String, task: String,
             tab: String, profile: String) throws {
            self.viewer = viewer
            self.visit = visit
            page = try BrowserWatchDocument(handoff: handoff, document: document, session: session,
                                            task: task, tab: tab, profile: profile)
        }
    }

    let selection: Selection
    let current: () -> Selection?
    let accepted: (BrowserWatchHold) throws -> Void
    let stopped: () -> Void
}

/// One approved main document. A new document at the same URL, or returning
/// to the same handoff after expiry, requires a new review.
// spec[ref view.browser.embedded] spec[ref session.live.revocation]
@MainActor
final class BrowserWatchHold {
    let id = UUID()
    let selection: BrowserWatchOffer.Selection
    let origin: String
    var document: UUID { selection.document }
    private let deadline: ContinuousClock.Instant
    private let current: () -> Bool
    private let stop: () -> Void
    private let read: () async throws -> CGImage
    private var disconnect: (() -> Void)?
    private var ended = false
    #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
    private var approval: TabInteractionHost?

    func install(_ decision: TabInteractionHost) throws {
        guard valid(), approval == nil, disconnect == nil, selection.viewer.device == .mac
        else { throw TabLinkError.unauthorized }
        approval = decision
    }
    #endif

    init(selection: BrowserWatchOffer.Selection, origin: String,
         current: @escaping () -> Bool, stop: @escaping () -> Void,
         read: @escaping () async throws -> CGImage, now: ContinuousClock.Instant = .now) {
        self.selection = selection
        self.origin = origin
        self.current = current
        self.stop = stop
        self.read = read
        deadline = now + .seconds(120)
    }

    func valid(at now: ContinuousClock.Instant = .now) -> Bool {
        guard !ended, now < deadline, current(), !ended else {
            hangUp(id)
            return false
        }
        return true
    }

    func hangUp(_ connection: UUID) {
        guard connection == id, !ended else { return }
        invalidate()
        stop()
    }

    func invalidate() {
        guard !ended else { return }
        ended = true
        let close = disconnect
        disconnect = nil
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        approval = nil
        #endif
        close?()
    }

    #if canImport(VaporWatchTransport)
    /// Only the authenticated transport may request a picture. It must
    /// validate the signed receipt for the preceding picture first.
    func publish(transferring fd: Int32, sign: @escaping (Data) throws -> Data,
                 encode: @escaping @MainActor (CGImage) async throws -> Data) throws -> TabWatchPublisher {
        guard valid(), disconnect == nil else {
            if fd >= 0 { Darwin.close(fd) }
            hangUp(id)
            throw TabLinkError.expired
        }
        do {
            let publisher = try TabWatchPublisher(transferring: fd, id: id, peer: selection.viewer.peer,
                visit: selection.visit, handoff: selection.page.handoff, session: selection.page.session, task: selection.page.task,
                tab: selection.page.tab, profile: selection.page.profile, document: document, origin: origin, sign: sign,
                current: { [weak self] in self?.valid() == true },
                picture: { [weak self] in
                    guard let self, valid() else { throw TabLinkError.expired }
                    let pixels = try await read()
                    guard valid() else { throw TabLinkError.expired }
                    let data = try await encode(pixels)
                    guard valid() else { throw TabLinkError.expired }
                    return data
                }, stopped: { [weak self, id] in self?.hangUp(id) })
            guard valid() else {
                publisher.close()
                throw TabLinkError.expired
            }
            #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
            if let approval {
                try publisher.allowTapAndScroll(approval)
                self.approval = nil
            }
            #endif
            disconnect = { publisher.close() }
            return publisher
        } catch {
            // A failed or duplicate publication consumes this approval.
            hangUp(id)
            throw error
        }
    }
    #endif
}
#endif

#if os(macOS) && compiler(>=6.2) && canImport(VaporWatchTransport) && VAPOR_BROWSER_PRIVATE_WATCH
extension BrowserWatchHold {
    /// The signaling owner retains the stream. Only after its opening is
    /// complete may the encoder read the sealed connection's live status.
    func serve(transferring fd: Int32, peer: TabPeer, visit: UUID, sign: @escaping (Data) throws -> Data,
               live: @escaping @Sendable () -> Bool, encoder: TabWatchEncoder) async throws {
        try await TabWatchClient.serve(transferring: fd, peer: peer, visit: visit,
            current: { [weak self] in self?.valid() == true }) { udp in
            try publish(transferring: udp, sign: sign) { [weak self] image in
                try await encoder.encode(image) { [weak self] in self?.valid() == true && live() }
            }
        }
    }
}
#endif
