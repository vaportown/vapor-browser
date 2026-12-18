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

    package static let live = PhoneServices(registration: {
        let identity = try PhoneIdentity.load()
        return Registration(host: try identity.host(), save: identity.save)
    }, forget: PhoneIdentity.forget, listen: { receive in
        try PhoneSocket(home: FileManager.default.homeDirectoryForCurrentUser, receive: receive)
    })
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
    private let services: PhoneServices
    private let owner: () -> BrowserWatchDocument?
    private var route: NSKeyValueObservation?
    private let prompt = WorkflowPrompt()
    private var socket: PhoneSocket?
    private var localHost: TabLocalHost?
    private var channel: PhoneExchange?
    private var page: PhoneWebPage?
    private var watch: BrowserWatchHold?
    private var monitor: Any?
    private var timer: Task<Void, Never>?
    private var origin: String?
    private var stopping = false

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
            if let request = services.watch { request.stopped(); return }
            active.stop()
            if active.window === window || current != nil { return }
        }
        guard matches(), !view.isLoading, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil else {
            if let request = services.watch { request.stopped(); return }
            footer.showPhoneMessage("Wait for the tab to finish loading, then choose iPhone.")
            return
        }
        if let request = services.watch, owner() != request.selection.page {
            request.stopped()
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
              active.services.watch == nil, active.page != nil, PhoneOffer.origin(of: url) == origin else {
            interrupted(in: window)
            return false
        }
        return true
    }

    package static func loading(_ loading: Bool, in window: NSWindow) {
        guard let active = current, active.window === window else { return }
        guard active.services.watch == nil, let page = active.page else { active.stop(); return }
        if loading { page.navigationStarted() } else { page.navigationFinished() }
    }

    package static func documentChanged(in window: NSWindow) {
        guard let active = current, active.window === window, active.services.watch != nil else { return }
        active.stop()
    }

    package static func interrupted(in window: NSWindow) {
        guard let active = current, active.window === window else { return }
        active.stop("Sharing stopped. Continue on your Mac.")
    }

    private var valid: Bool {
        Self.current === self && !stopping && matches() && window.isVisible && !window.isMiniaturized
            && view.window === window && (page != nil || !view.isLoading) && !Task.isCancelled
            && (page == nil || window.occlusionState.contains(.visible))
            && (origin == nil || PhoneOffer.origin(of: view.url) == origin)
    }

    private func start() async {
        guard valid else { stop(); return }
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

    private func reviewWatch(_ request: BrowserWatchOffer, identity: PhoneServices.Registration) async throws {
        let selected = request.selection
        guard selected.page.handoff == handoff, owner() == selected.page,
              let viewer = identity.watchViewer, viewer == selected.viewer, viewer.peer == identity.host.peer,
              request.current() == selected,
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
        let choice = await prompt.choose(in: window, title: viewer.device.title, detail: viewer.device.detail(origin),
            options: ["Allow watching"], armAfter: .milliseconds(500))
        guard choice == 0, valid, document.documentID(in: view) == generation,
              owner() == selected.page, request.current() == selected else { stop(); return }
        try installTakeover()
        footer.showPhoneStatus(viewer.device.status(origin))
        window.contentView?.layoutSubtreeIfNeeded()
        let page = PhoneWebPage(view: view, document: document, origin: origin)
        self.page = page
        let size = view.bounds.size, scale = window.backingScaleFactor
        try await page.begin()
        let hold = BrowserWatchHold(selection: selected, origin: origin, current: { [weak self] in
            guard let self else { return false }
            return valid && !view.isLoading && document.documentID(in: view) == generation
                && view.bounds.size == size && window.backingScaleFactor == scale && window.attachedSheet == nil
                && !footer.phoneButton.isHidden && footer.onPhone != nil
                && owner() == selected.page && request.current() == selected
        }, stop: { [weak self] in self?.stop() }, read: { [weak page] in
            guard let page else { throw TabLinkError.expired }
            return try await page.watchPicture()
        })
        guard hold.valid() else { stop(); return }
        watch = hold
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
        for name in [NSApplication.willHideNotification, NSApplication.willResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(interrupt), name: name, object: nil)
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

    @objc private func visibilityChanged(_ note: Notification) {
        if page != nil && !window.occlusionState.contains(.visible) { stop() }
    }

    private func stop(_ message: String? = nil) {
        guard Self.current === self, !stopping else { return }
        stopping = true
        if let request = services.watch {
            route?.invalidate()
            route = nil
            document.onReplacement = nil
            watch?.invalidate()
            watch = nil
            request.stopped()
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
