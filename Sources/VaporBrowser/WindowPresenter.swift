// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporBrowserUI

/// Puts agent handoff windows in front of the person without interrupting them. It reads presence
/// first: a request waits while the Mac is locked or asleep, waits briefly for a typing pause, opens
/// behind other apps during a call or screen share, and keeps keyboard focus during video.
///
/// Presence is read off the main thread, so WebKit and the daemon's routes keep running while a probe waits.
@MainActor
final class WindowPresenter {
    static let shared = WindowPresenter()

    private struct Entry {
        let handle: Weak
        /// When the request started waiting for a typing pause.
        var since: Date
        /// The last decision was to wait for the person to return.
        var away: Bool
    }

    private let probe = SystemPresenceProbe()
    private let policy = PresentationPolicy()
    private var pending: [ObjectIdentifier: Entry] = [:]
    /// Windows shown without focus. Clicking the Dock icon brings the newest one forward.
    private var unattended: [Weak] = []
    private var timer: Timer?
    private var sampling = false
    private var observing = false
    private var latest: (report: PresenceReport, at: Date)?

    /// While everyone pending waits for the person to return, check this often; unlock and wake
    /// notifications check at once.
    static let awayInterval: TimeInterval = 3
    static let typingInterval: TimeInterval = 0.5

    private final class Weak {
        weak var handle: TabHandle?
        init(_ handle: TabHandle) { self.handle = handle }
    }

    /// Loads CoreAudio, CoreMediaIO, and IOKit once at daemon start, so the first handoff reads presence quickly.
    func warm() {
        Task { _ = await report() }
    }

    /// A fresh presence reading, taken off the main thread.
    func report() async -> PresenceReport {
        let probe = probe
        let report = await Task.detached(priority: .userInitiated) { probe.report() }.value
        latest = (report, Date())
        return report
    }

    /// Reads presence off the main thread, then shows `handle`'s window or queues it.
    @discardableResult
    func present(_ handle: TabHandle, now: Bool) async -> PresentationOutcome {
        pending.removeValue(forKey: ObjectIdentifier(handle))
        if now { return apply(handle, report: nil, now: true, entry: nil) }
        let report = await report()
        // The person or another request may have ended the handoff during the reading.
        guard handle.hasActiveHandoff else { return handle.presentation ?? PresentationOutcome(mode: .shown) }
        return apply(handle, report: report, now: false, entry: nil)
    }

    /// For callers that cannot wait: uses a reading from the last two seconds, or queues the window
    /// and reads presence off the main thread at once.
    @discardableResult
    func presentSoon(_ handle: TabHandle, now: Bool) -> PresentationOutcome {
        pending.removeValue(forKey: ObjectIdentifier(handle))
        if now { return apply(handle, report: nil, now: true, entry: nil) }
        if let latest, Date().timeIntervalSince(latest.at) < 2 {
            return apply(handle, report: latest.report, now: false, entry: nil)
        }
        let outcome = PresentationOutcome(mode: .waitingForTypingPause, reason: "checking whether the person is busy")
        handle.presentation = outcome
        pending[ObjectIdentifier(handle)] = Entry(handle: Weak(handle), since: Date(), away: false)
        schedule(after: 0)
        return outcome
    }

    /// The window to bring forward when the person clicks the Dock icon, if one was shown without focus.
    func takeUnattended() -> TabHandle? {
        while let last = unattended.popLast() {
            if let handle = last.handle, handle.hasActiveHandoff { return handle }
        }
        return nil
    }

    func forget(_ handle: TabHandle) {
        pending.removeValue(forKey: ObjectIdentifier(handle))
        unattended.removeAll { $0.handle == nil || $0.handle === handle }
        handle.presentation = nil
    }

    func activate(_ handle: TabHandle) {
        show(handle, mode: .activate)
        handle.presentation = PresentationOutcome(mode: .shown)
        unattended.removeAll { $0.handle == nil || $0.handle === handle }
    }

    private func apply(_ handle: TabHandle, report: PresenceReport?, now: Bool, entry: Entry?) -> PresentationOutcome {
        var since = entry?.since ?? Date()
        // Typing after an unlock is usually the password: count the pause from the return.
        if entry?.away == true, report?.state != .away { since = Date() }
        let decision: PresentationDecision
        if let report {
            decision = policy.decide(report, now: now, browserIsActive: NSApp.isActive,
                                     typingWaited: Date().timeIntervalSince(since))
        } else {
            decision = .activate
        }
        let outcome = PresentationOutcome(decision, presence: report?.state)
        handle.presentation = outcome
        switch decision {
        case .activate:
            activate(handle)
        case .showWithoutFocus:
            show(handle, mode: .regardless)
            remember(handle)
        case .showBehind:
            show(handle, mode: .behind)
            remember(handle)
        case .waitForReturn:
            pending[ObjectIdentifier(handle)] = Entry(handle: Weak(handle), since: since, away: true)
            schedule()
        case .waitForTypingPause:
            pending[ObjectIdentifier(handle)] = Entry(handle: Weak(handle), since: since, away: false)
            schedule()
        }
        return outcome
    }

    private func remember(_ handle: TabHandle) {
        unattended.removeAll { $0.handle == nil || $0.handle === handle }
        unattended.append(Weak(handle))
        NSApp.requestUserAttention(.informationalRequest)
    }

    private enum Mode { case activate, regardless, behind }

    private func show(_ handle: TabHandle, mode: Mode) {
        let window = handle.window
        NSApp.setActivationPolicy(.regular)
        // A window the person already sees keeps its place; only a hidden or minimized one moves.
        let moving = !window.isVisible || window.isMiniaturized
        if window.isMiniaturized { window.deminiaturize(nil) }
        if moving { place(window) }
        switch mode {
        case .activate:
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        case .regardless:
            window.orderFrontRegardless()
        case .behind:
            window.order(.below, relativeTo: 0)
        }
    }

    /// Moves the window to the screen with the pointer, inside its visible area.
    private func place(_ window: NSWindow) {
        let screens = NSScreen.screens.map(\.visibleFrame)
        guard !screens.isEmpty else { return }
        let minimum = window.minSize.width > 0 ? window.minSize : NSSize(width: 560, height: 388)
        let frame = WindowPlacement.frame(current: window.frame, screens: screens, pointer: NSEvent.mouseLocation,
                                          minimumSize: minimum, preferredSize: NSSize(width: 1280, height: 900))
        if frame != window.frame { window.setFrame(frame, display: window.isVisible) }
    }

    private func schedule(after delay: TimeInterval? = nil) {
        observeReturn()
        guard !pending.isEmpty else {
            timer?.invalidate()
            timer = nil
            return
        }
        let interval = delay ?? (pending.values.allSatisfy(\.away) ? Self.awayInterval : Self.typingInterval)
        if let timer, timer.isValid, timer.fireDate <= Date().addingTimeInterval(interval) { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { _ in
            Task { @MainActor in await WindowPresenter.shared.tick() }
        }
    }

    /// Unlocking, waking the screens, or switching back to this account checks at once.
    private func observeReturn() {
        guard !observing else { return }
        observing = true
        let wake: @Sendable (Notification) -> Void = { _ in
            Task { @MainActor in WindowPresenter.shared.schedule(after: 0) }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: wake)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main, using: wake)
        }
    }

    private func tick() async {
        timer = nil
        pending = pending.filter { _, entry in
            guard let handle = entry.handle.handle, handle.hasActiveHandoff else {
                entry.handle.handle?.presentation = nil
                return false
            }
            return true
        }
        guard !pending.isEmpty else { return }
        guard !sampling else { schedule(); return }
        sampling = true
        let report = await report()
        sampling = false
        for (key, entry) in pending {
            pending.removeValue(forKey: key)
            guard let handle = entry.handle.handle, handle.hasActiveHandoff else { continue }
            _ = apply(handle, report: report, now: false, entry: entry)
        }
        schedule()
    }
}
