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
    var stopMessage: (() -> String?)?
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
    #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport)
    private weak var phoneOwner: AnyObject?
    #if VAPOR_PRIVATE_TAB_CONTROL && canImport(VaporWatchTransport)
    private var phoneApproval: AnyObject?
    #endif
    #endif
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
        #if VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport)
        phoneApproval = nil
        #endif
        #endif
        close?()
    }

    #if canImport(VaporWatchTransport)
    /// Only the authenticated transport may request a picture. It must
    /// validate the signed receipt for the preceding picture first.
    func publish(transferring fd: Int32, sign: @escaping @Sendable (Data) throws -> Data,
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
    #if VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport)
    #if VAPOR_PRIVATE_TAB_CONTROL
    var phoneInputApproved: Bool { phoneApproval != nil }

    @available(macOS 26, *)
    func installPhone(current: @escaping @MainActor () -> Bool, captureID: @escaping @MainActor () -> UUID?,
                      apply: @escaping @MainActor (TabInteractionAction, UUID, ContinuousClock.Instant) async throws -> Void) throws {
        guard valid(), phoneApproval == nil, disconnect == nil, selection.viewer.device == .iPhone
        else { throw TabLinkError.unauthorized }
        phoneApproval = TabWatchPairedApproval(id: id, peer: selection.viewer.peer, handoff: selection.page.handoff,
            document: document, origin: origin, current: current, captureID: captureID,
            apply: { [weak self] action, stamp, until in
                guard let self, valid(), let owner = phoneOwner as? BrowserWatchPhone,
                      owner.selection == selection, current(), .now < until else { throw TabLinkError.expired }
                try await owner.validate()
                guard valid(), phoneOwner === owner, owner.sourceCurrent, current(), .now < until, captureID() == stamp
                else { throw TabLinkError.expired }
                try await apply(action, stamp, until)
            })
    }
    #endif

    @available(macOS 26, *)
    func attachPhone(_ owner: BrowserWatchPhone) throws {
        guard selection.viewer.device == .iPhone, selection == owner.selection, disconnect == nil, valid()
        else { throw TabLinkError.unauthorized }
        phoneOwner = owner
        disconnect = { [weak owner] in owner?.close() }
    }

    @available(macOS 26, *)
    func servePhone(_ owner: BrowserWatchPhone, sender: TabWatchPairedSender,
                    sign: @escaping TabWatchPairedHost.Sign, encoder: TabWatchEncoder) async throws {
        guard phoneOwner === owner, owner.sourceCurrent, valid(), sender.live else { throw TabLinkError.expired }
        #if VAPOR_PRIVATE_TAB_CONTROL
        let decision = phoneApproval as? TabWatchPairedApproval
        phoneApproval = nil
        if sender.requestedTapAndScroll {
            guard let decision else { throw TabLinkError.unauthorized }
            try sender.approveTapAndScroll(decision)
        }
        #endif
        let page = selection.page
        let permitted: @MainActor @Sendable () -> Bool = { [weak self, weak sender, weak owner] in
            guard let self, let owner, phoneOwner === owner, owner.sourceCurrent, sender?.live == true else { return false }
            return valid()
        }
        try await sender.publish(id: id, peer: selection.viewer.peer, handoff: page.handoff, session: page.session,
            task: page.task, tab: page.tab, profile: page.profile, document: document, origin: origin,
            current: permitted, sign: sign, picture: { [weak self, weak owner] in
                guard let self, let owner, permitted() else { throw TabLinkError.expired }
                try await owner.validate()
                guard permitted() else { throw TabLinkError.expired }
                let image = try await read()
                try await owner.validate()
                guard permitted() else { throw TabLinkError.expired }
                let data = try await encoder.encode(image, current: permitted)
                try await owner.validate()
                guard permitted() else { throw TabLinkError.expired }
                return data
            }, stopped: { [weak self, id] in self?.hangUp(id) })
    }
    #endif

    /// The signaling owner retains the stream. Only after its opening is
    /// complete may the encoder read the sealed connection's live status.
    func serve(transferring fd: Int32, peer: TabPeer, visit: UUID, sign: @escaping @Sendable (Data) throws -> Data,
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
