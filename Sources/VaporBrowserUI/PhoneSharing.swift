// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import AppKit
import VaporTabLink
import WebKit

/// Keep the key and local transport outside the window lifecycle. The hosted
/// fixture supplies an in-memory signing key and an isolated service socket.
@available(macOS 26, *)
@MainActor
package struct PhoneServices {
    struct Registration {
        let host: TabHost
        let save: (TabPeer) throws -> Void
        var watchViewer: BrowserWatchViewer?
    }
    let registration: () throws -> Registration
    let forget: () throws -> Void
    let listen: (@escaping PhoneSocket.Receive) throws -> PhoneSocket
    // The production pairing path offers only the existing stills session.
    var watch: BrowserWatchOffer?
    var mac: (any BrowserWatchMacService)?
    var watchPage: BrowserWatchDocument? {
        #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
        if let destination { return destination }
        #endif
        return watch?.selection.page ?? mac?.page
    }
    var isWatch: Bool { watchPage != nil }

    package func stopWatch() {
        watch?.stopped()
        mac?.close()
    }

    package static let live = PhoneServices(registration: {
        let identity = try PhoneIdentity.load()
        return Registration(host: try identity.host(), save: identity.save)
    }, forget: PhoneIdentity.forget, listen: { receive in
        try PhoneSocket(home: FileManager.default.homeDirectoryForCurrentUser, receive: receive)
    })

    #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
    var destination: BrowserWatchDocument?

    package static func chooseWatchDestination(_ page: BrowserWatchDocument) -> Self {
        var services = live
        services.destination = page
        return services
    }

    /// Only a distinct local Watch action can select this service. The
    /// ordinary iPhone offer and its still-image permission are unchanged.
    package static func watchOnPhone(_ page: BrowserWatchDocument, in window: NSWindow) async throws -> Self {
        guard let window = window as? HandoffWindow, window.permitsPhoneWatch else { throw TabLinkError.expired }
        let (identity, credential) = try await PhoneIdentity.watchPair()
        try Task.checkCancellation()
        let service = try BrowserWatchPhone(page, window: window, credential: credential, listen: live.listen)
        return PhoneServices(registration: {
            try Registration(host: identity.host(), save: { _ in throw TabLinkError.unauthorized },
                             watchViewer: service.selection.viewer)
        }, forget: { throw TabLinkError.unauthorized }, listen: live.listen, watch: service.offer)
    }
    #endif
}

/// Only a local button in a persistent handoff can create this object. The
/// socket is absent until the person requests pairing or offers this tab.
/// spec[impl view.remote.biometric-presence+2]
@available(macOS 26, *)
@MainActor
package final class PhoneSharing: NSObject {
    private static var current: PhoneSharing?

    /// Pairing and the local review sheet never count as an offer.
    package static func isOffering(_ handoff: UUID, in window: NSWindow) -> Bool {
        guard let current, current.window === window, current.handoff == handoff,
              !current.stopping else { return false }
        if let mac = current.services.mac {
            return mac.ready && current.focus != nil && current.valid
                && current.owner() == mac.page && current.watch?.valid() != false
        }
        return current.watch?.valid() == true || current.channel?.hasOffer == true
    }
    private let handoff: UUID
    private let window: NSWindow
    private let view: WKWebView
    private let document: PhonePageBridge
    private let footer: HandoffFooterView
    private let matches: () -> Bool
    private let hold: (Bool) -> Void
    private let complete: () -> Void
    private var services: PhoneServices
    #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
    private var lookup: Task<Void, Never>?
    private var lookupDeadline: ContinuousClock.Instant?
    #endif
    private let owner: () -> BrowserWatchDocument?
    private var route: NSKeyValueObservation?
    private let prompt = WorkflowPrompt()
    private var socket: PhoneSocket?
    private var localHost: TabLocalHost?
    private var channel: PhoneExchange?
    private var page: PhoneWebPage?
    private var watch: BrowserWatchHold?
    private var focus: BrowserWatchFocus?
    private var receiver: NSRunningApplication?
    private var monitor: Any?
    private var timer: Task<Void, Never>?
    private var origin: String?
    private var stopping = false
    #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
    private var interactionApproved = false
    #endif

    private init(handoff: UUID, window: NSWindow, view: WKWebView, document: PhonePageBridge,
                 footer: HandoffFooterView,
                 matches: @escaping () -> Bool, hold: @escaping (Bool) -> Void, complete: @escaping () -> Void,
                 owner: @escaping () -> BrowserWatchDocument?, services: PhoneServices) {
        self.handoff = handoff
        self.window = window
        self.view = view
        self.document = document
        self.footer = footer
        self.matches = matches
        self.hold = hold
        self.complete = complete
        self.services = services
        self.owner = owner
    }

    package static func present(handoff: UUID, window: NSWindow, view: WKWebView, document: PhonePageBridge,
                                footer: HandoffFooterView,
                                matches: @escaping () -> Bool, hold: @escaping (Bool) -> Void,
                                complete: @escaping () -> Void, owner: @escaping () -> BrowserWatchDocument? = { nil },
                                services: PhoneServices = .live) {
        if let active = current {
            // A viewer request cannot displace a local review or an approved
            // session. Only a local action can take over the current window.
            if services.isWatch { services.stopWatch(); return }
            active.stop()
            if active.window === window || current != nil { return }
        }
        guard matches(), !view.isLoading, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil else {
            if services.isWatch { services.stopWatch(); return }
            footer.showPhoneMessage("Wait for the tab to finish loading, then choose iPhone.")
            return
        }
        if let page = services.watchPage, owner() != page {
            services.stopWatch()
            return
        }
        let controller = PhoneSharing(handoff: handoff, window: window, view: view, document: document,
                                      footer: footer,
                                      matches: matches, hold: hold, complete: complete, owner: owner, services: services)
        current = controller
        hold(true)
        controller.observe()
        Task { await controller.start() }
    }

    package static func withdraw(from window: NSWindow) {
        guard let active = current, active.window === window else { return }
        active.stop()
    }

    package static func allowsNavigation(from window: NSWindow, to url: URL?) -> Bool {
        guard let active = current, !active.stopping, active.window === window, let origin = active.origin,
              !active.services.isWatch, active.page != nil, PhoneOffer.origin(of: url) == origin else {
            interrupted(in: window)
            return false
        }
        return true
    }

    package static func loading(_ loading: Bool, in window: NSWindow) {
        guard let active = current, active.window === window else { return }
        guard !active.services.isWatch, let page = active.page else { active.stop(); return }
        if loading { page.navigationStarted() } else { page.navigationFinished() }
    }

    package static func documentChanged(in window: NSWindow) {
        guard let active = current, active.window === window, active.services.isWatch else { return }
        active.stop()
    }

    package static func interrupted(in window: NSWindow) {
        guard let active = current, active.window === window else { return }
        active.stop("Sharing stopped. Continue on your Mac.")
    }

    private var valid: Bool {
        Self.current === self && !stopping && matches() && window.isVisible && !window.isMiniaturized
            && view.window === window && (page != nil || !view.isLoading) && !Task.isCancelled
            && ((page == nil && focus == nil) || window.occlusionState.contains(.visible) || permittedMacOverlap)
            && (focus == nil || validMacWindow)
            && (origin == nil || PhoneOffer.origin(of: view.url) == origin)
    }

    private func start() async {
        guard valid else { stop(); return }
        #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
        if let page = services.destination {
            do { try await chooseDestination(for: page) }
            catch { stop("Couldn’t review this tab. Choose Watch to try again.") }
            return
        }
        #endif
        if let mac = services.mac {
            do { try await reviewMac(mac) }
            catch { stop("Couldn’t watch this tab in Vapor. Keep both windows open and try again.") }
            return
        }
        let identity: PhoneServices.Registration
        do {
            identity = try services.registration()
        } catch PhoneIdentity.Failure.secureEnclaveUnavailable {
            stop("Sharing needs a Mac with a Secure Enclave.")
            return
        } catch {
            if valid, services.watch == nil { await forget(detail: "Vapor Browser couldn’t read this Mac’s pairing. Forget it to pair again.") }
            stop()
            return
        }
        do {
            let host = identity.host
            if let request = services.watch {
                try await reviewWatch(request, identity: identity)
                return
            }
            let exchange = PhoneExchange(host: host)
            channel = exchange
            if host.peer == nil {
                let qr = try exchange.invite()
                try listen(identity: identity)
                try await pair(qr)
                guard valid, host.peer != nil else { stop(); return }
            }
            guard let origin = PhoneOffer.origin(of: view.url) else {
                stop("Choose an HTTPS page to share a tab.")
                return
            }
            self.origin = origin
            let choice = await prompt.choose(in: window, title: "Your paired iPhone", detail:
                "Your iPhone can view, tap, and scroll \(origin) for up to 10 minutes. "
                + "Screen updates use Cloud Relay or your local network if you choose it on iPhone. "
                + "Use your Mac to type. Using this window stops sharing.",
                options: ["Share tab", "Forget iPhone…"], armAfter: .milliseconds(500))
            guard valid else { stop(); return }
            if choice == 1 {
                await forget(detail: "Your iPhone will need a new QR code to connect to Vapor Browser on this Mac.")
                stop()
                return
            }
            guard choice == 0 else { stop(); return }
            try listen(identity: identity)
            try installTakeover()
            footer.showPhoneStatus("Preparing tab · \(origin)")
            window.contentView?.layoutSubtreeIfNeeded()
            let page = PhoneWebPage(view: view, document: document, origin: origin)
            self.page = page
            try await page.begin()
            guard valid else { stop(); return }
            try exchange.share(handoff, origin: origin)
            footer.showPhoneStatus("Waiting for iPhone · \(origin)")
        } catch PhoneWebPage.Failure.unsupported {
            stop("Use your Mac for sign-in forms and embedded pages.")
        } catch {
            stop("Couldn’t share this tab. Continue on your Mac.")
        }
    }

    #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
    private func ownsReview(_ page: BrowserWatchDocument, generation: UUID) -> Bool {
        valid && NSApp.isActive && window.isKeyWindow && window.occlusionState.contains(.visible)
            && !view.isHiddenOrHasHiddenAncestor && owner() == page && document.documentID(in: view) == generation
    }

    /// Hold the original tab during selection. Only the chosen device
    /// can start its own review. Never fall back to an ordinary phone offer.
    private func chooseDestination(for page: BrowserWatchDocument) async throws {
        let (generation, origin) = try prepareReview(page)
        guard ownsReview(page, generation: generation) else { throw TabLinkError.expired }
        #if VAPOR_PRIVATE_TAB_CONTROL
        let target = await BrowserWatchDestination.choose(origin, in: window, using: prompt, supportsPhoneInput: true)
        #else
        let target = await BrowserWatchDestination.choose(origin, in: window, using: prompt)
        #endif
        guard let target, ownsReview(page, generation: generation) else { stop(); return }
        switch target {
        case .mac:
            services = .watchOnMac(page)
            await start()
        case .phone:
            let deadline = ContinuousClock.now + .seconds(8)
            lookupDeadline = deadline
            lookup = Task { [weak self] in
                do {
                    guard let window = self?.window, self?.ownsReview(page, generation: generation) == true
                    else { throw TabLinkError.expired }
                    let choice = try await PhoneServices.watchOnPhone(page, in: window)
                    guard let self, self.ownsReview(page, generation: generation), .now < deadline,
                          choice.watch?.selection.page == page, choice.mac == nil else {
                        choice.stopWatch()
                        throw TabLinkError.expired
                    }
                    self.lookupDeadline = nil
                    self.lookup = nil
                    self.services = choice
                    await self.start()
                } catch {
                    self?.stop("Couldn’t confirm your paired iPhone. Choose iPhone to check pairing.")
                }
            }
        }
    }
    #endif

    private func prepareReview(_ page: BrowserWatchDocument) throws -> (UUID, String) {
        guard page.handoff == handoff, owner() == page,
              let generation = document.documentID(in: view), let origin = PhoneOffer.origin(of: view.url),
              footer.onPhone != nil, !footer.phoneButton.isHidden else { throw TabLinkError.unauthorized }
        self.origin = origin
        document.onReplacement = { [weak self] in self?.stop() }
        // pushState and fragment navigation can change the page without a
        // main-frame load. Revoke before another picture can be authorized.
        route = view.observe(\.url, options: [.old, .new]) { [weak self] _, change in
            if let old = change.oldValue ?? nil, let new = change.newValue ?? nil,
               old.absoluteString.utf8.elementsEqual(new.absoluteString.utf8) { return }
            MainActor.assumeIsolated { self?.stop() }
        }
        return (generation, origin)
    }

    private func reviewWatch(_ request: BrowserWatchOffer, identity: PhoneServices.Registration) async throws {
        let selected = request.selection
        guard let viewer = identity.watchViewer, viewer == selected.viewer, viewer.peer == identity.host.peer,
              request.current() == selected else { throw TabLinkError.unauthorized }
        let (generation, origin) = try prepareReview(selected.page)
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
        if viewer.device == .iPhone, services.mac == nil {
            let choice = await BrowserWatchChoice.review(origin, in: window, using: prompt, phone: true)
            guard let choice, ownsReview(selected.page, generation: generation), request.current() == selected
            else { stop(); return }
            try installTakeover()
            interactionApproved = choice == .tapAndScroll
            let label = interactionApproved ? "Taps and scrolling allowed on iPhone" : "Read-only on iPhone"
            footer.showPhoneStatus("\(label) · \(origin)")
            // Unlike a Mac transfer, the source window must stay key and
            // visible on the original Space throughout every capture and action.
            try await beginWatch(request, generation: generation, origin: origin, local: { [weak self] in
                guard let self else { return false }
                return ownsReview(selected.page, generation: generation) && self.window.isOnActiveSpace
            })
            return
        }
        #endif
        let approved = await prompt.ask(in: window, title: viewer.device.title, detail: viewer.device.detail(origin),
            accept: "Allow watching", armAfter: .milliseconds(500))
        guard approved, valid, document.documentID(in: view) == generation,
              owner() == selected.page, request.current() == selected else { stop(); return }
        try installTakeover()
        footer.showPhoneStatus(viewer.device.status(origin))
        try await beginWatch(request, generation: generation, origin: origin, local: nil)
    }

    private var frontmost: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    private var validMacWindow: Bool {
        guard let focus, let receiver, !receiver.isTerminated,
              !NSApp.isHidden, window.isOnActiveSpace, window.visibleFrameIntersectsScreen, window.alphaValue > 0,
              !view.isHiddenOrHasHiddenAncestor, focus.valid(frontmost: frontmost) else { return false }
        return !focus.verified || (receiver.isActive && !receiver.isHidden)
    }

    private var permittedMacOverlap: Bool {
        guard validMacWindow, let focus, let receiver else { return false }
        return focus.permitsOverlap(frontmost: frontmost, receiverVisible: !receiver.isHidden)
    }

    private var canReadOnMac: Bool {
        validMacWindow && focus?.canRead(frontmost: frontmost) == true
    }

    /// Browser initiates consent while this exact document is visible. The
    /// Mac viewer has one minute to request it from its own foreground panel.
    private func reviewMac(_ mac: any BrowserWatchMacService) async throws {
        guard services.watch == nil, NSApp.isActive, window.isKeyWindow,
              window.occlusionState.contains(.visible) else { throw TabLinkError.unauthorized }
        let (generation, origin) = try prepareReview(mac.page)
        let process = try await mac.receiver()
        guard valid, NSApp.isActive, window.isKeyWindow, window.occlusionState.contains(.visible),
              document.documentID(in: view) == generation, owner() == mac.page,
              let app = NSRunningApplication(processIdentifier: process.pid), !app.isTerminated
        else { throw TabLinkError.expired }
        receiver = app
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        let choice = await BrowserWatchChoice.review(origin, in: window, using: prompt)
        let approved = choice != nil
        #else
        let approved = await prompt.ask(in: window, title: "Watch in Vapor on this Mac?",
            detail: "Vapor can show \(origin) for up to two minutes. It can’t tap, scroll, or type. "
                + "Switch to Vapor, choose Watch here within a minute and verify it’s you. "
                + "Choose Stop sharing or switch to another app to stop.",
            accept: "Allow watching", armAfter: .milliseconds(500))
        #endif
        guard approved, valid, NSApp.isActive, window.occlusionState.contains(.visible),
              document.documentID(in: view) == generation, owner() == mac.page, !app.isTerminated
        else { stop(); return }
        try installTakeover()
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        if choice == .tapAndScroll {
            try mac.chooseTapAndScroll()
            interactionApproved = true
        }
        #endif
        let transfer = BrowserWatchFocus(source: getpid(), receiver: process)
        focus = transfer
        footer.showPhoneStatus("Waiting for Vapor · \(origin)")
        window.contentView?.layoutSubtreeIfNeeded()
        guard validMacWindow else { throw TabLinkError.expired }
        let (connected, request) = try await mac.wait()
        let until = ContinuousClock.now + .seconds(2)
        while !transfer.verified && valid && .now < until { try await Task.sleep(for: .milliseconds(10)) }
        guard valid, transfer.claim(connected, frontmost: frontmost), canReadOnMac,
              request.selection.viewer.device == .mac, request.selection.page == mac.page,
              document.documentID(in: view) == generation, owner() == mac.page,
              request.current() == request.selection else { throw TabLinkError.unauthorized }
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        let access = interactionApproved ? "Tap and scroll in Vapor" : "Read-only in Vapor"
        footer.showPhoneStatus("\(access) · \(origin)")
        #else
        footer.showPhoneStatus("Read-only in Vapor · \(origin)")
        #endif
        try await beginWatch(request, generation: generation, origin: origin, local: { [weak self] in
            self?.canReadOnMac == true
        })
    }

    private func beginWatch(_ request: BrowserWatchOffer, generation: UUID, origin: String,
                            local: (@MainActor () -> Bool)?) async throws {
        let selected = request.selection
        window.contentView?.layoutSubtreeIfNeeded()
        let page = PhoneWebPage(view: view, document: document, origin: origin, localWatch: local)
        self.page = page
        let size = view.bounds.size, scale = window.backingScaleFactor
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        if interactionApproved {
            guard local != nil, (selected.viewer.device == .mac) == (services.mac != nil)
            else { throw TabLinkError.unauthorized }
            try await page.beginInteraction()
        } else { try await page.begin() }
        #else
        try await page.begin()
        #endif
        let hold = BrowserWatchHold(selection: selected, origin: origin, current: { [weak self] in
            guard let self else { return false }
            return valid && local?() != false && !view.isLoading && document.documentID(in: view) == generation
                && view.bounds.size == size && window.backingScaleFactor == scale && window.attachedSheet == nil
                && !footer.phoneButton.isHidden && footer.onPhone != nil
                && owner() == selected.page && request.current() == selected
        }, stop: { [weak self] in self?.stop(request.stopMessage?()) }, read: { [weak page] in
            guard let page else { throw TabLinkError.expired }
            return try await page.watchPicture()
        })
        guard hold.valid() else { stop(); return }
        watch = hold
        #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
        if interactionApproved {
            if let mac = services.mac {
                try hold.install(page.control(hold: hold, takeSigner: { try mac.takeTapAndScrollSigner() }))
            } else {
                #if VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport)
                try page.installPhoneControl(hold: hold)
                #else
                throw TabLinkError.unauthorized
                #endif
            }
        }
        #endif
        try request.accepted(hold)
        if !hold.valid() { stop() }
    }

    private func pair(_ payload: String) async throws {
        let size: CGFloat = 174
        guard let code = BrowserQRCode.image(payload, size: size) else { throw TabLinkError.unavailable }
        let image = NSImageView()
        BrowserSurface.layer(image)
        image.imageScaling = .scaleNone
        image.image = code
        image.setAccessibilityLabel("One-time iPhone pairing code")
        image.widthAnchor.constraint(equalToConstant: size).isActive = true
        image.heightAnchor.constraint(equalToConstant: size).isActive = true
        defer { image.image = nil }
        await prompt.wait(in: window, title: "Pair your iPhone", detail:
            "In Vapor on iPhone, go to Settings → Connected Macs. Under this Mac, tap Vapor Browser, then Scan pairing code. The code expires in two minutes.",
            accessory: image) {}
    }

    private func forget(detail: String) async {
        let accepted = await prompt.ask(in: window, title: "Forget this iPhone?", detail: detail,
                                        accept: "Forget iPhone", armAfter: .milliseconds(500), destructive: true)
        guard accepted, valid else { return }
        do {
            try services.forget()
            stop("iPhone removed. Choose iPhone to pair again.")
        } catch {
            stop("Couldn’t remove this iPhone. Check Keychain access and try again.")
        }
    }

    private func listen(identity: PhoneServices.Registration) throws {
        guard socket == nil else { return }
        socket = try services.listen { [weak self] request in
            guard let self else { throw TabLinkError.unavailable }
            return try await self.receive(request, identity: identity)
        }
    }

    private func receive(_ request: PhoneEnvelope, identity: PhoneServices.Registration,
                         local: Bool = false) async throws -> Data {
        guard valid, let channel else { throw TabLinkError.unavailable }
        let enrolling = channel.pairing
        if enrolling {
            guard let sheet = window.attachedSheet, sheet.isVisible, sheet.sheetParent === window
            else { throw TabLinkError.unavailable }
        } else {
            guard page != nil, window.attachedSheet == nil else { throw TabLinkError.unavailable }
        }
        do {
            let result = try await channel.receive(request, local: local, persist: { peer in
                guard self.valid, enrolling else { throw TabLinkError.expired }
                try identity.save(peer)
            }, capture: {
                guard self.valid, let page = self.page else { throw TabLinkError.expired }
                return try await page.capture()
            }, apply: { command, picture in
                guard self.valid, let page = self.page else { throw TabLinkError.expired }
                try await page.apply(command, to: picture)
            })
            guard valid else { throw TabLinkError.expired }
            if enrolling {
                prompt.cancel()
            } else if channel.stopped {
                stop()
                if channel.returnedToAgent { complete() }
            } else if channel.isOpen, let origin, !local {
                if channel.localStream == nil {
                    localHost?.close()
                    localHost = nil
                } else if localHost == nil, let stream = channel.localStream, let peer = identity.host.peer {
                    // A denied or unavailable local network leaves the paired path in place.
                    localHost = try? TabLocalHost(stream: stream) { [weak self] bytes in
                        guard let self else { throw TabLinkError.unavailable }
                        return try await self.receive(PhoneEnvelope(local: bytes, peer: peer),
                                                      identity: identity, local: true)
                    }
                }
                footer.showPhoneStatus("Sharing with iPhone · \(origin)")
            }
            return result
        } catch PhoneWebPage.Failure.unsupported {
            stop("This page needs your Mac. Sharing stopped.")
            throw TabLinkError.unavailable
        } catch {
            if channel.stopped { stop("Connection ended. Choose iPhone to try again.") }
            throw error
        }
    }

    private func observe() {
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification, NSWindow.willMoveNotification,
                     NSWindow.willStartLiveResizeNotification, NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(interrupt), name: name, object: window)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(interrupt),
                                               name: NSApplication.willHideNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leaving),
                                               name: NSApplication.willResignActiveNotification, object: nil)
        if services.isWatch {
            let center = NSWorkspace.shared.notificationCenter
            center.addObserver(self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification,
                               object: nil)
            center.addObserver(self, selector: #selector(interrupt), name: NSWorkspace.activeSpaceDidChangeNotification,
                               object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(interrupt), name: name, object: nil)
        }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, self.valid, self.watch?.valid() != false else { self?.stop(); return }
                #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
                if let deadline = self.lookupDeadline, .now >= deadline {
                    self.stop("The pairing check timed out. Choose Watch to try again.")
                    return
                }
                #endif
                do { try self.channel?.check() } catch {
                    self.stop("Sharing expired. Choose iPhone to start again.")
                    return
                }
            }
        }
    }

    /// A local action revokes permission before the event can reach the page.
    /// Consume that action so a shifted control cannot receive the same click.
    private func installTakeover() throws {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                              .scrollWheel, .swipe, .magnify, .rotate]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            self.stop()
            return nil
        }
        if monitor == nil { throw TabLinkError.unavailable }
    }

    @objc private func interrupt(_ note: Notification) { stop() }

    @objc private func leaving(_ note: Notification) {
        guard let focus, focus.leaving() else { stop(); return }
    }

    @objc private func activated(_ note: Notification) {
        guard let focus else { return }
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              focus.activate(app.processIdentifier) else { stop(); return }
        let process = focus.receiver
        Task { [weak self] in
            let verified = await Task.detached { process.verify() }.value
            guard let self, self.focus === focus else { return }
            if !focus.checked(verified ? process.identity : nil, frontmost: self.frontmost) { self.stop() }
        }
    }

    @objc private func visibilityChanged(_ note: Notification) {
        if (page != nil || focus != nil) && !window.occlusionState.contains(.visible) && !permittedMacOverlap { stop() }
    }

    private func stop(_ message: String? = nil) {
        guard Self.current === self, !stopping else { return }
        stopping = true
        if services.isWatch {
            #if VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport)
            lookup?.cancel()
            lookup = nil
            lookupDeadline = nil
            #endif
            focus?.end()
            focus = nil
            receiver = nil
            route?.invalidate()
            route = nil
            document.onReplacement = nil
            watch?.invalidate()
            watch = nil
            services.stopWatch()
        }
        timer?.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        channel?.stop()
        localHost?.close()
        localHost = nil
        socket = nil
        prompt.cancel()
        page?.stop()
        document.channel.afterInput { [weak self] in
            guard let self, Self.current === self else { return }
            Self.current = nil
            if let monitor = self.monitor { NSEvent.removeMonitor(monitor) }
            self.footer.showPhoneStatus(nil)
            if let message { self.footer.showPhoneMessage(message) }
            self.hold(false)
        }
    }
}
#endif
