// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporBrowserUI

/// Puts agent handoff windows in front of the person without interrupting them. When vapord runs on
/// this Mac, each window takes a turn from vapord's attention line, so it waits behind other agents'
/// questions and shows the way vapord says. Without vapord, Browser reads presence itself: a request
/// waits while the Mac is locked or asleep, waits briefly for a typing pause, opens behind other apps
/// during a call or screen share, and keeps keyboard focus during video.
///
/// Presence and vapord are read off the main thread, so WebKit and the daemon's routes keep running.
@MainActor
final class WindowPresenter {
    static let shared = WindowPresenter()

    private struct Entry {
        let handle: Weak
        /// When the request started waiting for a typing pause.
        var since: Date
        /// The last decision was to wait for the person to return.
        var away: Bool
        /// Ask again after this long.
        var interval: TimeInterval = 0.5
    }

    /// A window's place in vapord's line.
    private struct Turn {
        let handle: Weak
        var id: String?
        var purpose: String
        var now: Bool
        var granted: Date?
        /// A request to vapord is on its way; a second one waits for it.
        var asking = false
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
    /// The vapord turn each window holds or waits for.
    private var turns: [ObjectIdentifier: Turn] = [:]
    private var renewTimer: Timer?
    /// Reads vapord's address and local token; replaceable in tests.
    var locate: () -> VapordAttention? = { VapordAttention.local() }
    private var located: (client: VapordAttention?, at: Date)?
    /// After vapord fails to answer, Browser uses its own presence rules until this time.
    private var quietUntil = Date.distantPast
    /// Asking vapord again before this long uses the address and token read last time.
    static let locateInterval: TimeInterval = 60
    static let quietInterval: TimeInterval = 30
    /// A window waiting for its turn, or for the person to return, asks vapord this often.
    static let turnInterval: TimeInterval = 3

    /// While everyone pending waits for the person to return, check this often; unlock and wake
    /// notifications check at once.
    static let awayInterval: TimeInterval = 3
    static let typingInterval: TimeInterval = 0.5

    /// A delayed presence or attention decision belongs to one presentation.
    /// The same tab can start another while the decision is in flight.
    @MainActor
    private final class Weak {
        private weak var tab: TabHandle?
        private let token: String?
        init(_ handle: TabHandle) {
            tab = handle
            token = handle.handoffSession.presentationToken
        }
        var handle: TabHandle? {
            tab?.handoffSession.presentationToken == token ? tab : nil
        }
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
    func present(_ handle: TabHandle, now: Bool, approval: Bool = false) async -> PresentationOutcome {
        pending.removeValue(forKey: ObjectIdentifier(handle))
        prepareTurn(handle, approval: approval, now: now)
        if now {
            // Show at once, and take a turn so other agents wait until this window is done.
            follow(handle)
            return apply(handle, report: nil, now: true, entry: nil)
        }
        let target = Weak(handle)
        if let decision = await turn(handle) {
            guard target.handle != nil, handle.hasActiveHandoff else { return handle.presentation ?? PresentationOutcome(mode: .shown) }
            return perform(handle, decision: decision, presence: nil, since: Date())
        }
        let report = await report()
        // The person or another request may have ended the handoff during the reading.
        guard target.handle != nil, handle.hasActiveHandoff else { return handle.presentation ?? PresentationOutcome(mode: .shown) }
        return apply(handle, report: report, now: false, entry: nil)
    }

    /// For callers that cannot wait: uses a reading from the last two seconds, or queues the window
    /// and reads presence off the main thread at once.
    @discardableResult
    func presentSoon(_ handle: TabHandle, now: Bool) -> PresentationOutcome {
        pending.removeValue(forKey: ObjectIdentifier(handle))
        prepareTurn(handle, approval: false, now: now)
        if now {
            follow(handle)
            return apply(handle, report: nil, now: true, entry: nil)
        }
        // With vapord, the turn is asked for on the next tick, off the main thread.
        if attention() == nil, let latest, Date().timeIntervalSince(latest.at) < 2 {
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
        releaseTurn(ObjectIdentifier(handle))
        unattended.removeAll { $0.handle == nil || $0.handle === handle }
        handle.presentation = nil
    }

    /// The handoff ended (Done, Cancel, or a finished review): give the turn to the next agent at once.
    func handoffEnded(_ handle: TabHandle) {
        guard !handle.hasActiveHandoff else { return }
        pending.removeValue(forKey: ObjectIdentifier(handle))
        releaseTurn(ObjectIdentifier(handle))
    }

    func activate(_ handle: TabHandle) {
        guard show(handle, mode: .activate) else {
            if handle.hasActiveHandoff { handle.mount(select: false) }
            remember(handle)
            return
        }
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
        return perform(handle, decision: decision, presence: report?.state, since: since)
    }

    private func perform(_ handle: TabHandle, decision: PresentationDecision, presence: PresenceState?,
                         since: Date) -> PresentationOutcome {
        var decision = decision
        if case .activate = decision, let workspace = handle.workspace, workspace.visible,
           handle.window !== workspace.window, !workspace.canSelectRequest {
            decision = .showWithoutFocus("another tab needs you")
        }
        let outcome = PresentationOutcome(decision, presence: presence)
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
            pending[ObjectIdentifier(handle)] = Entry(handle: Weak(handle), since: since, away: true,
                                                      interval: Self.awayInterval)
            schedule()
        case .waitForTypingPause:
            pending[ObjectIdentifier(handle)] = Entry(handle: Weak(handle), since: since, away: false,
                                                      interval: Self.typingInterval)
            schedule()
        case .waitForTurn:
            pending[ObjectIdentifier(handle)] = Entry(handle: Weak(handle), since: since, away: false,
                                                      interval: Self.turnInterval)
            schedule()
        }
        return outcome
    }

    /// vapord's client, re-read at most once a minute, and nil for a while after vapord failed to answer.
    private func attention() -> VapordAttention? {
        guard Date() >= quietUntil else { return nil }
        if let located, Date().timeIntervalSince(located.at) < Self.locateInterval { return located.client }
        let client = locate()
        located = (client, Date())
        return client
    }

    private func quiet() {
        quietUntil = Date().addingTimeInterval(Self.quietInterval)
        located = nil
    }

    /// Records the purpose and urgency of the window's next request. A different tab at a reused
    /// address never inherits another window's turn.
    private func prepareTurn(_ handle: TabHandle, approval: Bool, now: Bool) {
        let key = ObjectIdentifier(handle)
        if let turn = turns[key], turn.handle.handle !== handle { releaseTurn(key) }
        var turn = turns[key] ?? Turn(handle: Weak(handle), id: nil, purpose: "window", now: false)
        turn.purpose = approval ? "approval" : "window"
        turn.now = now
        // Showing again keeps the grant time: only a new handoff, after `handoffEnded` released
        // the turn, starts the longest-hold clock again.
        turns[key] = turn
    }

    /// For a window already on screen: asks for its turn, and keeps its place in line until vapord
    /// grants it, so other agents wait until this window is done.
    private func follow(_ handle: TabHandle) {
        let target = Weak(handle)
        Task {
            while let current = target.handle, current.hasActiveHandoff,
                  let decision = await self.turn(current), PresentationOutcome(decision, presence: nil).isPending {
                try? await Task.sleep(for: .seconds(Self.turnInterval))
            }
        }
    }

    /// Asks vapord for this window's turn, or about the turn it already has. Nil when vapord does not
    /// answer or the turn ended, so the caller falls back to Browser's own presence rules.
    private func turn(_ handle: TabHandle) async -> PresentationDecision? {
        let key = ObjectIdentifier(handle)
        guard let client = attention(), var turn = turns[key], turn.handle.handle === handle else { return nil }
        // Another request for this window is on its way: wait for its answer on the next tick.
        guard !turn.asking else { return .waitForTypingPause("checking whether the person is busy") }
        turn.asking = true
        turns[key] = turn
        let pid = getpid()
        var reply = await client.ask(id: turn.id, purpose: turn.purpose, now: turn.now, pid: pid)
        if turn.id != nil, reply == .notFound || reply.ended {
            // The turn expired or vapord restarted: ask for a new one.
            turn.id = nil
            turn.granted = nil
            reply = await client.ask(id: nil, purpose: turn.purpose, now: turn.now, pid: pid)
        }
        // The handoff ended, or the window was forgotten, while vapord answered.
        guard turns[key]?.handle === turn.handle, turn.handle.handle === handle, handle.hasActiveHandoff else {
            if case .answer(let answer) = reply, !reply.ended { Task { await client.release(id: answer.id) } }
            if turns[key]?.handle === turn.handle { turns[key]?.asking = false }
            return nil
        }
        // Write back only what vapord answered: `present` may have changed the purpose meanwhile.
        func settle(id: String?, granted: Date?) {
            turns[key]?.id = id
            turns[key]?.granted = granted
            turns[key]?.asking = false
        }
        switch reply {
        case .unreachable:
            // Keep the id: vapord may answer about it next time.
            quiet()
            settle(id: turn.id, granted: turn.granted)
            return nil
        case .notFound:
            settle(id: nil, granted: nil)
            return nil
        case .answer(let answer):
            guard let decision = PresentationDecision(vapord: answer) else {
                settle(id: nil, granted: nil)
                return nil
            }
            settle(id: answer.id, granted: answer.state == "held" ? (turn.granted ?? Date()) : nil)
            scheduleRenewal()
            return decision
        }
    }

    private func releaseTurn(_ key: ObjectIdentifier) {
        guard let turn = turns.removeValue(forKey: key), let id = turn.id, let client = located?.client ?? locate() else { return }
        Task { await client.release(id: id) }
    }

    /// Keeps held turns alive while their windows are up, for at most `VapordAttention.longestHold`,
    /// and releases turns whose window went away.
    private func scheduleRenewal() {
        guard renewTimer == nil, turns.values.contains(where: { $0.id != nil }) else { return }
        renewTimer = Timer.scheduledTimer(withTimeInterval: VapordAttention.renewInterval, repeats: true) { _ in
            Task { @MainActor in WindowPresenter.shared.renew() }
        }
    }

    private func renew() {
        for (key, turn) in turns {
            guard let handle = turn.handle.handle, handle.hasActiveHandoff else {
                releaseTurn(key)
                continue
            }
            // A waiting turn is asked about by the presenter's own ticks; a hold stops renewing at its limit.
            guard pending[key] == nil, let id = turn.id, !turn.asking, let granted = turn.granted,
                  case let left = VapordAttention.longestHold - Date().timeIntervalSince(granted), left >= 1,
                  let client = attention() else { continue }
            // Never extend the hold past the longest hold from the grant.
            let hold = min(VapordAttention.holdSeconds, Int(left))
            Task { @MainActor in
                let reply = await client.ask(id: id, hold: hold)
                // A hold vapord ended or forgot is not this window's any more.
                if reply == .notFound || reply.ended, self.turns[key]?.id == id {
                    self.turns[key]?.id = nil
                    self.turns[key]?.granted = nil
                }
            }
        }
        if !turns.values.contains(where: { $0.id != nil }) {
            renewTimer?.invalidate()
            renewTimer = nil
        }
    }

    private func remember(_ handle: TabHandle) {
        unattended.removeAll { $0.handle == nil || $0.handle === handle }
        unattended.append(Weak(handle))
        NSApp.requestUserAttention(.informationalRequest)
    }

    private enum Mode { case activate, regardless, behind }

    @discardableResult
    private func show(_ handle: TabHandle, mode: Mode) -> Bool {
        guard handle.mount(select: mode == .activate || handle.workspace?.visible != true) else { return false }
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
        return true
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
        let interval = delay ?? pending.values.map(\.interval).min() ?? Self.typingInterval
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
        var report: PresenceReport?
        for (key, entry) in pending {
            guard pending[key]?.handle === entry.handle else { continue }
            pending.removeValue(forKey: key)
            guard let handle = entry.handle.handle, handle.hasActiveHandoff else { continue }
            if let decision = await turn(handle) {
                guard entry.handle.handle != nil, handle.hasActiveHandoff else { continue }
                _ = perform(handle, decision: decision, presence: nil, since: entry.since)
                continue
            }
            if report == nil { report = await self.report() }
            guard let report, entry.handle.handle != nil, handle.hasActiveHandoff else { continue }
            _ = apply(handle, report: report, now: false, entry: entry)
        }
        sampling = false
        schedule()
    }
}
