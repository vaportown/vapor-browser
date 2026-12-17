// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import CoreImage.CIFilterBuiltins
import VaporBrowserCore

@MainActor
enum PhonePasskeyPreference {
    static let key = "PhonePasskeysEnabled"
    static let didDisable = Notification.Name("town.vapor.browser.phonePasskeysDisabled")
    static var isAvailable: Bool { PhonePasskeyWorker.bundledExecutable() != nil }

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }

    static var isEnabled: Bool {
        get { isEnabled(in: .standard) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            if !newValue, let identifier = Bundle.main.bundleIdentifier {
                DistributedNotificationCenter.default().postNotificationName(didDisable, object: identifier, userInfo: nil, deliverImmediately: true)
            }
        }
    }
}

@MainActor
package protocol PhonePasskeySession: AnyObject {
    var isAvailable: Bool { get }
    func perform(_ request: PhonePasskeyRequest, approved: Bool, deadline: ContinuousClock.Instant) async throws -> PhonePasskeyReply
}

/// Owns the native ceremony and one worker per approved request. The phone's private key
/// remains with the phone. Only WebAuthn response bytes leave the sheet for the page.
@MainActor
package final class WindowPhonePasskeys: PhonePasskeySession {
    enum Status: Sendable { case qr(String), connected, awaitingApproval }

    private final class Ceremony {
        let id: UUID
        let answer: CheckedContinuation<PhonePasskeyReply, any Error>
        var sheet: Task<Void, Never>?
        var worker: Task<Void, Never>?
        var timeout: Task<Void, Never>?

        init(id: UUID, answer: CheckedContinuation<PhonePasskeyReply, any Error>) {
            self.id = id
            self.answer = answer
        }
    }

    private static var active = false
    private var ceremony: Ceremony?
    private weak var window: NSWindow?
    private let prompt = WorkflowPrompt()
    private let armDelay: Duration
    private let enabled: @MainActor () -> Bool
    private let exchange: @MainActor (PhonePasskeyRequest, @MainActor (Status) throws -> Void) async throws -> PhonePasskeyReply
    private var cancelledUntil = ContinuousClock.now

    package convenience init(window: NSWindow) {
        self.init(window: window, enabled: { PhonePasskeyPreference.isAvailable && PhonePasskeyPreference.isEnabled }) { request, status in
            try await PhonePasskeyWorker.exchange(request, status: status)
        }
    }

    init(
        window: NSWindow, enabled: @escaping @MainActor () -> Bool, armDelay: Duration = .milliseconds(500),
        exchange: @escaping @MainActor (PhonePasskeyRequest, @MainActor (Status) throws -> Void) async throws -> PhonePasskeyReply
    ) {
        self.window = window
        self.enabled = enabled
        self.armDelay = armDelay
        self.exchange = exchange
    }

    package var isAvailable: Bool { enabled() }

    package func perform(_ request: PhonePasskeyRequest, approved: Bool, deadline: ContinuousClock.Instant) async throws -> PhonePasskeyReply {
        guard isAvailable, let window, window.isVisible, !window.isMiniaturized else {
            throw PasskeyError.notAllowed("Using a phone needs a person at this window.", notice: .needsPerson)
        }
        guard ContinuousClock.now < deadline else {
            throw PasskeyError.notAllowed("The phone passkey request timed out. Try again from the site.", notice: .phoneUnavailable)
        }
        guard !Self.active, ContinuousClock.now >= cancelledUntil else {
            throw PasskeyError.notAllowed("A phone passkey request is in progress or was cancelled. Try again in a few seconds.")
        }
        Self.active = true
        defer { Self.active = false }

        let id = UUID()
        // Settings may be open in a second copy of the desktop app. A disable event revokes a
        // QR code already on screen as well as preventing a later request.
        let notifications = DistributedNotificationCenter.default()
        let observer = Bundle.main.bundleIdentifier.map { identifier in
            notifications.addObserver(forName: PhonePasskeyPreference.didDisable, object: identifier, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(id, .failure(PasskeyError.abort)) }
            }
        }
        defer { if let observer { notifications.removeObserver(observer) } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { answer in
                guard !Task.isCancelled else { answer.resume(throwing: PasskeyError.abort); return }
                let active = Ceremony(id: id, answer: answer)
                ceremony = active
                active.sheet = Task { [weak self] in
                    await self?.present(request, in: window, approved: approved, id: id)
                }
                active.timeout = Task { [weak self] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    self?.finish(id, .failure(PasskeyError.notAllowed(
                        "The phone passkey request timed out. Try again from the site.", notice: .phoneUnavailable
                    )))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .failure(PasskeyError.abort)) }
        }
    }

    private func present(_ request: PhonePasskeyRequest, in window: NSWindow, approved: Bool, id: UUID) async {
        let site = WindowPasskeyPresence.display(request.rpID, limit: 120)
        let title = request.operation == .create ? "Save a passkey on your phone" : "Sign in with your phone"
        let detail: String
        if let frame = request.frame {
            detail = WindowPasskeyPresence.embeddedSignInText(origin: frame.origin, topOrigin: frame.topOrigin, site: request.rpID)
        } else if let relatedOrigin = request.relatedOrigin {
            let requester = WindowPasskeyPresence.display(relatedOrigin, limit: 160)
            detail = request.operation == .create
                ? "\(requester) wants to create a passkey for \(site) on your phone."
                : "\(requester) wants to sign in to \(site) using a passkey on your phone."
        } else {
            detail = request.operation == .create
                ? "Create a passkey for \(site) on your phone."
                : "Use a passkey for \(site) from your phone."
        }
        if !approved || request.frame != nil {
            let accepted = await prompt.ask(in: window, title: title, detail: detail, accept: "Use phone", armAfter: armDelay)
            guard ceremony?.id == id, !Task.isCancelled else { return }
            guard accepted else { finish(id, .failure(cancelled())); return }
        }
        guard isAvailable, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil else {
            finish(id, .failure(PasskeyError.abort))
            return
        }
        let view = PhonePasskeyQRView()
        await prompt.wait(in: window, title: title, detail: detail, accessory: view) {
            ceremony?.worker = Task { [weak self] in
                await self?.exchange(request, in: view, parent: window, id: id)
            }
        }
        if ceremony?.id == id { finish(id, .failure(cancelled())) }
    }

    private func exchange(_ request: PhonePasskeyRequest, in view: PhonePasskeyQRView, parent: NSWindow, id: UUID) async {
        do {
            try Task.checkCancellation()
            let result = try await exchange(request) { status in try view.show(status) }
            try Task.checkCancellation()
            guard isAvailable, let sheet = view.window, sheet.isVisible, parent.attachedSheet === sheet,
                  parent.isVisible, !parent.isMiniaturized else { throw PasskeyError.abort }
            finish(id, .success(result))
        } catch {
            finish(id, .failure(error))
        }
    }

    private func finish(_ id: UUID, _ result: Result<PhonePasskeyReply, any Error>) {
        guard let active = ceremony, active.id == id else { return }
        ceremony = nil
        active.sheet?.cancel()
        active.worker?.cancel()
        active.timeout?.cancel()
        prompt.cancel()
        active.answer.resume(with: result)
    }

    private func cancelled() -> PasskeyError {
        cancelledUntil = .now.advanced(by: .seconds(10))
        return .notAllowed("The phone passkey request was cancelled.")
    }
}

private final class PhonePasskeyQRView: NSView {
    private let status = BrowserSurface.label("Preparing QR code…", size: 12, color: .white, mono: true)
    private let image = NSImageView()

    init() {
        super.init(frame: .zero)
        BrowserSurface.layer(self)
        BrowserSurface.layer(image)
        image.imageScaling = .scaleNone
        image.setAccessibilityLabel("Passkey QR code")
        image.isHidden = true

        let column = NSStackView(views: [image, status])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 270),
            heightAnchor.constraint(equalToConstant: 215),
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 196),
            image.heightAnchor.constraint(equalToConstant: 196),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ update: WindowPhonePasskeys.Status) throws {
        switch update {
        case .qr(let payload):
            guard let code = Self.makeImage(payload) else {
                throw PasskeyError.notAllowed("Vapor Browser could not display the passkey QR code.", notice: .phoneUnavailable)
            }
            image.image = code
            image.isHidden = false
            status.stringValue = "Scan with your phone’s camera."
        case .connected:
            image.image = nil
            image.isHidden = true
            status.stringValue = "Connecting to your phone…"
        case .awaitingApproval:
            status.stringValue = "Continue on your phone."
        }
    }

    private static func makeImage(_ payload: String) -> NSImage? {
        let prefix = "FIDO:/"
        guard payload.hasPrefix(prefix), (20...512).contains(payload.utf8.count),
              payload.utf8.dropFirst(prefix.utf8.count).allSatisfy({ (48...57).contains($0) }) else { return nil }
        return BrowserQRCode.image(payload, size: 196)
    }
}

@MainActor
enum BrowserQRCode {
    // Share Core Image's rendering resources across small images. Each
    // request gets a fresh filter and no cached intermediate images.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func image(_ payload: String, size: CGFloat) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { return nil }
        let quietZone = code.extent.insetBy(dx: -4, dy: -4)
        let scale = floor(size / quietZone.width)
        guard scale >= 1 else { return nil }
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        let raster = code.composited(over: CIImage(color: .white).cropped(to: quietZone)).transformed(by: transform)
        guard let pixels = context.createCGImage(raster, from: quietZone.applying(transform)) else { return nil }
        return NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
    }
}
