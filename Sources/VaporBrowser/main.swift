// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif
import VaporBrowserCore
import VaporBrowserUI
import WebKit

private let appVersion = VaporBrowserVersion.current
private let pendingDesktopRelaunchVersionKey = "PendingDesktopRelaunchVersion"
private let defaultDaemonURL = ProcessInfo.processInfo.environment["VAPOR_BROWSER_URL"]
    ?? "http://\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"

// MARK: - Usage & Help

private func printHelp() {
    print(helpText())
}

private func helpText() -> String {
    """
    vapor-browser v\(appVersion) — Native macOS WKWebView browser daemon & MCP server

    USAGE:
      vapor-browser <command> [options]

    DAEMON & MCP COMMANDS:
      serve [--listen host:port] [--max-tabs <N>] [--idle-ttl <dur>]
                                            Start the background WKWebView daemon (default: 127.0.0.1:7846, 16 tabs, 30m idle TTL)
            [--auth-token-file <path>]      Require "Authorization: Bearer <token>", read from a file
                                            (env: VAPOR_BROWSER_SERVE_TOKEN). Required when --listen
                                            is not a loopback address.
            [--allow-unauthenticated]       Listen on a non-loopback address with no token
            [--allow-host <name,...>]       Extra Host names to answer to, e.g. a MagicDNS name
            [--allow-origin <origin,...>]   Web origins allowed to call the daemon (default: none)
      service <install|uninstall|status>    Manage the macOS LaunchAgent (town.vapor.browser)
      mcp [--url <url>] [--standalone]      Run stdio MCP server (proxies to daemon or runs in-process)
      checkout openrouter                   Add OpenRouter credits in a private window outside the daemon
      login <profile> [url] [--daemon-url <url>] [--message "..."] [--now]
                                            Sign in through the persistent Browser host; Return to agent keeps the page open
      skill                                 Print concise agent skill instructions (SKILL.md)
      setup-agents [--agent <claude|codex|antigravity|all>] [--dry-run] [--uninstall] [--json]
                                            Install global rules and SKILL.md for Claude Code, Codex, and Antigravity
      check-updates                         Show version and Sparkle automatic update feed status
      telemetry <status|enable|disable|reset>
                                            Show or change anonymous usage reporting (see README)
      mcp-config [--agent <name>] [--binary <path>] [--url <url>] [--json]
                                            Print ready-to-paste MCP config for coding agents
                                            Agents: claude, codex, antigravity, opencode, cursor,
                                                    windsurf, zed, goose, generic, all

    BROWSER CLI COMMANDS (talk to running daemon via --url or VAPOR_BROWSER_URL; auto-starts local daemon):
      health                                Check daemon health
      profiles                              List known profiles and WKWebsiteDataStore UUIDs
      profile-icon <profile> <name|auto|favicon:example.com>
                                            Use auto for local site icons or a symbol from profiles
                                            favicon:example.com sends that domain to Google
      tabs [--profile <name>]               List open tabs
      history sessions --profile <name> [--session <id>] [--limit N] [--offset N]
      history search <query> (--profile <name> | --desktop) [--limit N] [--offset N]
                                            Search local page metadata and session context
      handoff request <tabId> --message "..."  Show a task and return a durable request ID
      handoff status <id>                    Check whether the person has finished
      handoff wait <tabId> [--token <waitToken>] [--timeout <secs>]
                                            Wait for the person to finish a shown window; exits 3 with needsYou at the timeout
      presence [--json]                     Report whether the person is away, idle, typing, watching video, or on a call
      windows                               List agent windows: tab, profile, visible, minimized, frontmost, handoff
      pick <tabId> --message "..."           Ask the person to point to an element on this Mac
      context [id]                           List this session's tabs or resolve a prompt attachment
      article <documentId> [--save]          Export Markdown. --save needs Vapor with Links
      open [url] [--profile <name> | --ephemeral] [--agent-session <id>] [--reason "..."]
                                            Open a new tab (default: about:blank, profile: default)
      read --json <object>                  Read a table function and return its keyed receipt
      navigate <tabId> <url>                Navigate an open tab (increments snapshot epoch)
      snapshot <tabId> [--selector <css>] [--max-elements <N>] [--out <file>] [--json]
                                            Capture compact interactive element tree (@e1, @e2, ...)
      click <tabId> (<ref> --epoch <N> | --xy <x> <y>) [--pointer]
                                            Click an element ref at snapshot epoch N or viewport coords
                                            --pointer sends page events for a visible custom control
      type <tabId> <ref> <text> --epoch <N> [--submit]
                                            Type text into an element ref at snapshot epoch N
      press <tabId> <key>                   Dispatch a keyboard key press (e.g. Enter, Escape, Tab)
      scroll <tabId> [--direction down|up] [--pages <N>] [--count <N>] [--selector <css>] [--count-selector <css>]
                                            Scroll a tab or container and pump animation frames for virtualized lists
      wait <tabId> [--selector <css>] [--text <str>] [--timeout <secs>]
                                            Wait until a selector and/or text appears (default timeout: 10s)
      back <tabId>                          Navigate backward in tab history
      reload <tabId>                        Reload the current page
      logs <tabId> [--clear]                Read passive diagnostic logs (console/page/network/dialog)
      eval <tabId> <expression>             Evaluate JavaScript inside a tab
      screenshot <tabId> [--out <file> | --path <file>] [--annotate]
                                            Capture a PNG screenshot of a tab (optionally with @eN badges)
      teach <tabId> --as <name> [--capture-network --out <dir>]
                                            Record a UI workflow, or capture scrubbed JSON routes into a capability package
      op <list|inspect|test|install|run|prepare|confirm|capture> [options]
                                            Inspect, test, scaffold, or run site operations
      op health --profile <name>            Read success rates and cooldowns by operation and revision
      op export <id> --out <new-dir> [--bundled]
                                            Copy the active operation or the CLI's bundled version for editing
      op repair <dir> --base <revision>     Test and apply a local read projector against the active revision
      op restore <id> --base <revision>     Return to the bundled operation
      capabilities <tabId>                  List workflows available in this tab
      run <tabId> <name> [--json <object>]   Replay a workflow with named string inputs
      close <tabId>                         Close an open tab
      passkeys <profile>                    List the passkeys a profile saved in Vapor Browser
      passkeys delete <profile> <credentialId>
                                            Delete one of a profile's passkeys from this Mac
      show <tabId> [--message "..."] [--wait [--timeout <secs>]] [--now]
                                            Show a handoff window when the person can see it; Return to agent ends the wait
                                            Waits while the Mac is locked or the person types; opens behind during calls; --now overrides
      show [tabId] --hide                   Hide one agent window, or every agent window without a tabId

    GLOBAL OPTIONS:
      --url <http://host:port>              Daemon URL (env: VAPOR_BROWSER_URL, default: http://127.0.0.1:7846)
      VAPOR_BROWSER_TOKEN                   Bearer token sent to a daemon that requires one
      -h, --help                            Show this help message
      -v, --version                         Show version
    """
}

// MARK: - Argument Parsing Helpers

private func flagValue(_ name: String, in args: [String]) -> String? {
    for i in 0..<args.count {
        if args[i] == name, i + 1 < args.count {
            return args[i + 1]
        }
        let prefix = "\(name)="
        if args[i].hasPrefix(prefix) {
            return String(args[i].dropFirst(prefix.count))
        }
    }
    return nil
}

/// Whether `args` holds only `--url <value>`, `--url=<value>`, and the named switches.
/// A daemon too old for a command answers with a decoding error; say what to do instead.
private func daemonErrorText(_ error: String?) -> String {
    DaemonCompatibility.isUnknownCommand(error) ? DaemonCompatibility.updateMessage : (error ?? "Unknown error")
}

/// `handoff wait` and `show --wait --timeout` exit 3 when the timeout ends before the person finishes.
private func handoffExitCode(_ result: HandoffResult) -> Int32 {
    result.status == "needsYou" ? 3 : 0
}

private func onlyDaemonFlags(_ args: [String], allowing switches: Set<String>) -> Bool {
    var index = 0
    while index < args.count {
        let arg = args[index]
        if arg == "--url" {
            index += 2
            continue
        }
        guard arg.hasPrefix("--url=") || switches.contains(arg) else { return false }
        index += 1
    }
    return index == args.count
}

private func hasFlag(_ names: [String], in args: [String]) -> Bool {
    args.contains { arg in names.contains(arg) }
}

private func positionalArgs(in args: [String], valueFlags: Set<String>) -> [String] {
    var result: [String] = []
    var i = 0
    while i < args.count {
        let arg = args[i]
        if valueFlags.contains(arg) {
            i += 2
            continue
        }
        if valueFlags.contains(where: { arg.hasPrefix("\($0)=") }) {
            i += 1
            continue
        }
        if arg.hasPrefix("-") {
            i += 1
            continue
        }
        result.append(arg)
        i += 1
    }
    return result
}

// MARK: - macOS Standard Edit/App Menus (enables Cmd+C/V/A/Q in WKWebView)

@MainActor
func installStandardMenus(quitTitle: String = "Close Vapor Browser Windows") {
    let mainMenu = NSMenu()

    let appMenuItem = NSMenuItem()
    let appMenu = NSMenu()
    // ⌘Q reaches `DaemonAppDelegate.applicationShouldTerminate`, which hides the windows and
    // keeps the daemon serving: agents and other windows depend on it.
    appMenu.addItem(
        withTitle: quitTitle,
        action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q"
    )
    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    let editMenuItem = NSMenuItem()
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

    NSApp.mainMenu = mainMenu
}

// MARK: - Quit Handling

/// Keeps a person's Quit (⌘Q, Dock) from stopping the daemon: windows are hidden instead.
/// launchd and signal shutdowns, logout/restart, and Sparkle's relaunch still terminate.
@MainActor
final class DaemonAppDelegate: NSObject, NSApplicationDelegate {
    var allowTermination = false
    var opensDesktopOnLaunch = false
    var hideWindows: (() -> Void)?
    private let access = WorkflowPrompt()
    private var localServer: VaporHttpServer?
    private var desktopIdle: ServiceRestartWatcher?
    private var updateNotice: String?
    #if canImport(Sparkle)
    let updater = DaemonUpdaterDelegate()
    #endif

    var pendingUpdate: String? {
        #if canImport(Sparkle)
        updater.pendingVersion
        #else
        nil
        #endif
    }

    // A Finder launch can forward to the service and exit. Start Sparkle only in
    // the process that keeps the browser, even without a LaunchAgent.
    private func startDesktopUpdates() {
        #if canImport(Sparkle)
        guard opensDesktopOnLaunch, desktopIdle == nil, otherBrowserApp() == nil else { return }
        let (mode, _) = currentUpdateMode()
        guard mode != .off else { return }
        let watcher = ServiceRestartWatcher(
            managedByLaunchd: false, isIdleNow: { [weak self] in
                guard let self, let engine else { return false }
                return ServiceIdleTracker.isIdle(openTabs: engine.openTabCount, inFlightRequests: 0,
                                                 hasVisibleDesktopWindow: workspace.visible,
                                                 hasTemporaryAgentConnection: localServer != nil)
            }, decide: { _ in .none }, restart: {}
        )
        desktopIdle = watcher
        watcher.start()
        updater.start(for: self, mode: mode, watcher: watcher)
        #endif
    }

    func showUpdateNotice(_ text: String) {
        updateNotice = text
        presentUpdateNotice()
    }

    private func presentUpdateNotice() {
        if let updateNotice, workspace.visible, workspace.currentDesktop?.showUpdateNotice(updateNotice) == true {
            self.updateNotice = nil
        }
    }

    private var engine: WebKitEngine?
    private lazy var workspace: BrowserWorkspace = {
        let workspace = BrowserWorkspace()
        workspace.configureDesktop = { browser in
            let handoffs = SessionHandoffs.shared
            browser.liveHandoffs = { await TransientHandoffs.shared.list() }
            browser.onCheckPendingHandoffs = { try? await handoffs.recover() }
            browser.onFocusHandoff = { try await handoffs.focus($0) }
        }
        workspace.didHide = { [weak self] in
            if self?.opensDesktopOnLaunch == false { NSApp.setActivationPolicy(.accessory) }
        }
        return workspace
    }()

    var hasVisibleDesktopWindow: Bool { workspace.visible }

    func attach(_ engine: WebKitEngine) {
        self.engine = engine
        engine.workspace = workspace
        engine.startReaper()
        engine.startMemoryPressureMonitor()
        engine.hasVisibleDesktopWindow = { [weak self] in self?.hasVisibleDesktopWindow == true }
        engine.keepDockIcon = opensDesktopOnLaunch
        hideWindows = { [weak engine] in engine?.hideAllWindowsForQuit() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard opensDesktopOnLaunch else { return }
        workspace.allowAgents = { [weak self] in
            Task { @MainActor in await self?.connectAgents() }
        }
        if !workspace.visible && consumeUpdateRelaunch() {
            startDesktopUpdates()
            return
        }
        // LaunchServices sometimes starts the Finder process while launchd
        // is restoring the same app. Reopen that app without forwarding any
        // browsing data. An incoming URL already opened here takes priority.
        if !workspace.visible && (isInstalledServiceBinary() || otherBrowserApp() != nil) {
            Task { await reopenServiceOrShowDesktop() }
        } else {
            showDesktop()
        }
    }

    private func reopenServiceOrShowDesktop() async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !workspace.visible && ContinuousClock.now < deadline {
            if let app = otherBrowserApp(), app.isFinishedLaunching {
                let reopen = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                    eventID: AEEventID(kAEReopenApplication),
                    targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.processIdentifier),
                    returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                if let reply = try? reopen.sendEvent(options: .waitForReply, timeout: 1),
                   (reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0) == 0 {
                    NSApp.terminate(nil)
                    return
                }
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if !workspace.visible { showDesktop() }
    }

    /// The download works without an installer. Starting access is a local
    /// choice for this launch and writes no login item or agent instructions.
    private func connectAgents() async {
        guard localServer == nil, let engine,
              await access.ask(in: workspace.window, title: "Connect agents on this Mac?",
                  detail: "Local programs can use agent sign-ins and search history, including Personal. Quitting ends this connection. Agent commands can start the background service separately.",
                  accept: "Connect agents", armAfter: .milliseconds(500)) else { return }
        let (mode, reason) = currentUpdateMode()
        let pending: @MainActor () -> String? = { [weak self] in self?.pendingUpdate }
        let server = VaporHttpServer(dispatcher: McpDispatcher(engine: engine),
                                     featuresProvider: { [engine] in
            await MainActor.run {
                DaemonFeatures(version: VaporBrowserVersion.current, updatePending: pending(),
                               liveSessions: engine.openTabCount, updateMode: mode, updateModeReason: reason)
            }
        })
        localServer = server
        do {
            try server.start { [weak self, weak server] connected in
                guard let self, let server, localServer === server else { return }
                if connected {
                    workspace.allowAgents = nil
                    workspace.currentDesktop?.showNotice("Agents are connected on this Mac. Quit the app to end this connection.", onSeen: {})
                } else { connectionFailed() }
            }
        } catch { connectionFailed() }
    }

    private func connectionFailed() {
        workspace.allowAgents = { [weak self] in Task { @MainActor in await self?.connectAgents() } }
        localServer?.stop()
        localServer = nil
        workspace.currentDesktop?.showNotice("Couldn’t connect agents. Check whether another copy of Vapor Browser is running, then try again.", onSeen: {})
    }

    func applicationWillTerminate(_ notification: Notification) {
        access.cancel()
        localServer?.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !opensDesktopOnLaunch, isInstalledServiceBinary(), consumeUpdateRelaunch() { return false }
        // A handoff shown without focus bounced the Dock icon. A click on it means "show me that window".
        if let handle = WindowPresenter.shared.takeUnattended() {
            WindowPresenter.shared.activate(handle)
            return false
        }
        showDesktop()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where DesktopBrowserWindowController.accepts(url) {
            guard let browser = workspace.newDesktop() else { continue }
            if browser.open(url) { showDesktop() }
        }
    }

    private func showDesktop() {
        startDesktopUpdates()
        NSApp.setActivationPolicy(.regular)
        workspace.show()
        if let browser = workspace.currentDesktop {
            AppTelemetry.showDesktopNoticeIfNeeded { text, onSeen in browser.showNotice(text, onSeen: onSeen) }
            presentUpdateNotice()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if allowTermination || Self.isSystemQuit() {
            return .terminateNow
        }
        logStderr("Quit requested from a window; hiding windows and keeping the daemon running.")
        hideWindows?()
        workspace.hide()
        NSApp.setActivationPolicy(.accessory)
        return .terminateCancel
    }

    /// Logout, restart and shutdown send a quit Apple Event carrying a reason; refusing those would
    /// block the person's logout.
    private static func isSystemQuit() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass,
              event.eventID == kAEQuitApplication
        else {
            return false
        }
        return event.attributeDescriptor(forKeyword: kAEQuitReason) != nil
    }
}

@MainActor
private func runDesktopBrowser() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = DaemonAppDelegate()
    delegate.allowTermination = true
    delegate.opensDesktopOnLaunch = true
    let engine = WebKitEngine()
    delegate.attach(engine)
    app.delegate = delegate
    installStandardMenus(quitTitle: "Quit Vapor Browser")
    AppTelemetry.startDaemon()
    withExtendedLifetime(delegate) { app.run() }
}

#if canImport(Sparkle)
/// Installs downloaded updates without dialogs. ⌘Q no longer quits the daemon, so waiting for a
/// quit could wait forever: once an update is ready, it is installed as soon as the daemon is idle
/// (no window in use, no handoff, nothing in flight, no recent agent activity), checked every
/// minute. Sparkle then quits the daemon, replaces the bundle and relaunches it; the relaunch
/// restarts the LaunchAgent so launchd runs the new bundle (see `NoArgumentLaunch`).
@MainActor
final class DaemonUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    weak var appDelegate: DaemonAppDelegate?
    /// Whether restarting the daemon now would interrupt anyone. Set once the engine exists.
    private weak var watcher: ServiceRestartWatcher?
    private var controller: SPUStandardUpdaterController?

    // spec[impl update.apps.own-channel]
    func start(for appDelegate: DaemonAppDelegate, mode: UpdateMode, watcher: ServiceRestartWatcher) {
        guard controller == nil, mode != .off,
              BundlePlacement.allowsSelfUpdate(bundlePath: Bundle.main.bundleURL.path,
                                               hasBundleIdentifier: Bundle.main.bundleIdentifier != nil) else { return }
        self.appDelegate = appDelegate
        self.watcher = watcher
        let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        controller = updater
        updater.updater.automaticallyChecksForUpdates = mode == .auto
        updater.updater.automaticallyDownloadsUpdates = mode == .auto
        updater.startUpdater()
        if mode == .notify { startInformationChecks(updater.updater) }
        logStderr("Sparkle update mode: \(mode.rawValue).")
    }

    private var pendingInstall: (() -> Void)?
    private var pendingInstallVersion: String?
    private var retryTimer: Timer?
    private var foundUpdateThisCycle = false
    static let retryInterval: TimeInterval = 60

    private var informationTimer: Timer?
    private weak var informationUpdater: SPUUpdater?

    /// notify mode: probe the feed a minute after start and then daily, without dialogs or downloads.
    func startInformationChecks(_ updater: SPUUpdater) {
        informationUpdater = updater
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            MainActor.assumeIsolated { self?.informationUpdater?.checkForUpdateInformation() }
        }
        informationTimer = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.informationUpdater?.checkForUpdateInformation() }
        }
    }

    /// The version Sparkle has downloaded and will install once idle, for `GET /v1/features`.
    var pendingVersion: String? { pendingInstallVersion }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            if !self.foundUpdateThisCycle, self.informationTimer != nil {
                logStderr("Update \(version) is available (notify mode: not installing).")
                self.appDelegate?.showUpdateNotice("Vapor Browser \(version) is available.")
            }
            self.foundUpdateThisCycle = true
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        let code = (error as NSError?)?.code
        MainActor.assumeIsolated {
            let result: TelemetryUpdateResult
            if foundUpdateThisCycle {
                result = .available
            } else if error == nil || code == 1001 { // SUNoUpdateError
                result = .current
            } else {
                result = .error
            }
            foundUpdateThisCycle = false
            let (name, properties) = TelemetryEvents.updateChecked(result)
            AppTelemetry.recorder.record(name, properties)
        }
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        let install = UncheckedSendableBlock(immediateInstallHandler)
        MainActor.assumeIsolated {
            self.pendingInstallVersion = version
            guard let appDelegate, let watcher, ServiceRestartPolicy.canRelaunch(
                desktop: appDelegate.opensDesktopOnLaunch, managedByLaunchd: watcher.managedByLaunchd
            ) else {
                // Sparkle keeps the download for a normal exit. A no-argument
                // relaunch cannot reconstruct a manually configured listener.
                logStderr("Vapor Browser \(version) will install when the service stops.")
                self.appDelegate?.showUpdateNotice("Vapor Browser \(version) will install when the service stops.")
                return
            }
            logStderr("Vapor Browser \(version) will install when idle.")
            self.pendingInstall = install.block
            self.appDelegate?.showUpdateNotice("Vapor Browser \(version) will install when idle or on quit.")
            self.installIfIdle()
        }
        return true
    }

    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated {
            appDelegate?.allowTermination = true
        }
    }

    private func installIfIdle() {
        guard let install = pendingInstall else { return }
        if let watcher, watcher.idleForMs >= ServiceRestartPolicy.minimumIdleMs,
           currentUpdateMode().0 == .auto, otherBrowserApp() == nil {
            retryTimer?.invalidate()
            retryTimer = nil
            pendingInstall = nil
            if let version = pendingInstallVersion {
                UserDefaults.standard.set(version, forKey: pendingDesktopRelaunchVersionKey)
                pendingInstallVersion = nil
            }
            logStderr("Installing the downloaded update and relaunching.")
            AppTelemetry.recorder.notePendingUpdate(method: .sparkle)
            appDelegate?.allowTermination = true
            install()
            return
        }
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: Self.retryInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.installIfIdle() }
        }
    }
}

private struct UncheckedSendableBlock: @unchecked Sendable {
    let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
}
#endif

// MARK: - Signal Handling

private final class SignalHolder: @unchecked Sendable {
    var sources: [DispatchSourceSignal] = []
}

private let signalHolder = SignalHolder()

private func installShutdownSignals(_ handler: @escaping @Sendable () -> Void) {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler(handler: handler)
        source.resume()
        signalHolder.sources.append(source)
    }
}

// MARK: - Commands: serve, login, mcp, mcp-config

struct ServeTokenProblem: Error {
    let message: String
}

/// The token a daemon requires, from `--auth-token-file <path>` or `VAPOR_BROWSER_SERVE_TOKEN`.
/// It is never taken from the command line, where `ps` would show it, and a flag or variable that
/// is present but empty is an error rather than a daemon with no token.
func resolveServeToken(args: [String], environment: [String: String]) -> Result<String?, ServeTokenProblem> {
    if args.contains(where: { $0 == "--auth-token" || $0.hasPrefix("--auth-token=") }) {
        return .failure(ServeTokenProblem(message: "--auth-token is not accepted: other users can read command lines. Put the token in a file and pass --auth-token-file <path>."))
    }
    if args.contains("--auth-token-file") || args.contains(where: { $0.hasPrefix("--auth-token-file=") }) {
        guard let path = flagValue("--auth-token-file", in: args), !path.isEmpty else {
            return .failure(ServeTokenProblem(message: "--auth-token-file needs a path."))
        }
        let expanded = (path as NSString).expandingTildeInPath
        guard let contents = try? String(contentsOfFile: expanded, encoding: .utf8) else {
            return .failure(ServeTokenProblem(message: "Cannot read the token file '\(path)'."))
        }
        var info = stat()
        if stat(expanded, &info) == 0, info.st_mode & (S_IRWXG | S_IRWXO) != 0 {
            return .failure(ServeTokenProblem(message: "The token file '\(path)' can be read by other users. Run: chmod 600 \(path)"))
        }
        let token = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 16 else {
            return .failure(ServeTokenProblem(message: "The token in '\(path)' is empty or shorter than 16 characters."))
        }
        return .success(token)
    }
    if let raw = environment["VAPOR_BROWSER_SERVE_TOKEN"] {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 16 else {
            return .failure(ServeTokenProblem(message: "VAPOR_BROWSER_SERVE_TOKEN is set but empty or shorter than 16 characters."))
        }
        return .success(token)
    }
    return .success(nil)
}

@MainActor
private func runServe(args: [String]) -> Int32 {
    let environment = ProcessInfo.processInfo.environment
    let rawListen = flagValue("--listen", in: args)
        ?? environment["VAPOR_BROWSER_URL"]
        ?? "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"

    guard let parsed = parseListenAddress(rawListen) else {
        logStderr("Invalid --listen address '\(rawListen)'. Expected host:port (e.g. 127.0.0.1:7846).")
        return 2
    }

    let maxTabs: Int
    if let rawMaxTabs = flagValue("--max-tabs", in: args) {
        guard let parsedMax = Int(rawMaxTabs), parsedMax >= 1 else {
            logStderr("Invalid --max-tabs value '\(rawMaxTabs)' (expected integer >= 1).")
            return 2
        }
        maxTabs = parsedMax
    } else {
        maxTabs = TabReaperPolicy.defaultMaxTabs
    }

    let rawIdleTTL = flagValue("--idle-ttl", in: args) ?? "30m"
    guard let idleTTLMs = TabReaperPolicy.parseDurationMs(rawIdleTTL) else {
        logStderr("Invalid --idle-ttl value '\(rawIdleTTL)'. Expected duration like '30m', '2h', '60s', or '0' to disable.")
        return 2
    }

    // Who may call the daemon. Every mistake here fails closed: the daemon does not start.
    let allowedOrigins = RequestAdmission.parseList(
        flagValue("--allow-origin", in: args) ?? environment["VAPOR_BROWSER_ALLOWED_ORIGINS"]
    )
    let badOrigins = RequestAdmission.invalidOrigins(in: allowedOrigins)
    guard badOrigins.isEmpty else {
        logStderr("Invalid --allow-origin value(s): \(badOrigins.joined(separator: ", ")). Expected http(s)://host[:port]; 'null' and '*' are never accepted.")
        return 2
    }
    let serveToken: String?
    switch resolveServeToken(args: args, environment: environment) {
    case .success(let token):
        serveToken = token
    case .failure(let problem):
        logStderr(problem.message)
        return 2
    }
    let admission = RequestAdmission(
        listenHost: parsed.host,
        allowedHosts: RequestAdmission.parseList(
            flagValue("--allow-host", in: args) ?? environment["VAPOR_BROWSER_ALLOWED_HOSTS"]
        ),
        allowedOrigins: allowedOrigins,
        authToken: serveToken
    )
    if !admission.isLoopbackOnly, admission.authToken == nil, !hasFlag(["--allow-unauthenticated"], in: args) {
        logStderr(
            "Refusing to listen on \(parsed.host) without a token: anything that can reach that address could drive every signed-in profile. Pass --auth-token-file <path>, or --allow-unauthenticated if the network itself is the boundary."
        )
        return 2
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let appDelegate = DaemonAppDelegate()
    app.delegate = appDelegate
    installStandardMenus()

    let (updateMode, updateModeReason) = currentUpdateMode()
    let supervised = ServiceRestartPolicy.isLaunchdJob(env: environment) && isInstalledServiceBinary()
    let serviceReason = updateMode == .auto && !supervised
        ? "downloads automatically and installs when this service stops" : updateModeReason
    let reaperPolicy = TabReaperPolicy(maxTabs: maxTabs, idleTTLMs: idleTTLMs)
    let engine = WebKitEngine(reaperPolicy: reaperPolicy)
    appDelegate.attach(engine)

    let dispatcher = McpDispatcher(engine: engine, permitsLocalHistory: admission.isLoopbackOnly || admission.authToken != nil)
    let installedVersionProvider: @Sendable () -> String? = { installedBundleVersion() }
    let installedVersionAtStart = installedBundleVersion()
    let server = VaporHttpServer(
        host: parsed.host,
        port: parsed.port,
        dispatcher: dispatcher,
        featuresProvider: {
            await MainActor.run {
                let installed = installedVersionProvider()
                let pending = appDelegate.pendingUpdate
                    ?? installed.flatMap { $0 == appVersion || $0 == installedVersionAtStart ? nil : $0 }
                return DaemonFeatures(version: appVersion, updatePending: pending, liveSessions: engine.openTabCount,
                                      updateMode: updateMode, updateModeReason: serviceReason)
            }
        },
        admission: admission
    )

    do {
        try server.start()
    } catch {
        engine.stopBackgroundMonitors()
        logStderr("Failed to start HTTP server: \(error.localizedDescription)")
        return 1
    }

    AppTelemetry.startDaemon()
    WindowPresenter.shared.warm()
    let restartWatcher = ServiceRestartWatcher(
        managedByLaunchd: supervised,
        isIdleNow: { [weak engine, weak appDelegate] in
            ServiceIdleTracker.isIdle(
                openTabs: engine?.openTabCount ?? 0,
                inFlightRequests: server.openConnectionCount,
                hasVisibleDesktopWindow: appDelegate?.hasVisibleDesktopWindow == true
            )
        },
        decide: { idleForMs in
            ServiceRestartPolicy.decide(
                runningVersion: appVersion,
                installedVersion: installedVersionProvider(),
                installedVersionAtStart: installedVersionAtStart,
                managedByLaunchd: true,
                idleForMs: idleForMs
            )
        },
        restart: {
            server.stop()
            engine.stopBackgroundMonitors()
            appDelegate.allowTermination = true
            NSApp.terminate(nil)
        }
    )
    #if canImport(Sparkle)
    appDelegate.updater.start(for: appDelegate, mode: updateMode, watcher: restartWatcher)
    #endif
    restartWatcher.start()

    installShutdownSignals {
        logStderr("Shutting down vapor-browser daemon...")
        server.stop()
        DispatchQueue.main.async {
            engine.stopBackgroundMonitors()
            appDelegate.allowTermination = true
            NSApp.terminate(nil)
        }
    }

    withExtendedLifetime((restartWatcher, appDelegate)) { app.run() }
    return 0
}

@MainActor
private func runLogin(args: [String]) -> Int32 {
    let pos = positionalArgs(in: args, valueFlags: ["--url", "--daemon-url", "--message", "--agent-session", "--reason"])
    guard let rawProfile = pos.first else {
        logStderr("Usage: vapor-browser login <profile> [url] [--daemon-url <url>] [--message \"...\"]")
        return 2
    }

    let profile: String
    do {
        profile = try StoreId.normalizeProfile(rawProfile)
    } catch {
        logStderr(error.localizedDescription)
        return 2
    }

    let resolved = LoginHandoff.resolveTargets(
        positionalURL: pos.count > 1 ? pos[1] : nil,
        urlFlag: flagValue("--url", in: args),
        daemonURLFlag: flagValue("--daemon-url", in: args),
        defaultDaemonURL: defaultDaemonURL
    )
    let rawURL = resolved.pageURL
    let daemonURL = resolved.daemonURL
    let targetURL: URL
    if rawURL.contains("://") || rawURL.hasPrefix("about:") || rawURL.hasPrefix("file:") {
        guard let parsed = URL(string: rawURL) else {
            logStderr("Invalid URL: '\(rawURL)'")
            return 2
        }
        targetURL = parsed
    } else {
        guard let parsed = URL(string: "https://\(rawURL)") else {
            logStderr("Invalid URL: '\(rawURL)'")
            return 2
        }
        targetURL = parsed
    }

    let rawMessage = flagValue("--message", in: args)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let handoffMessage = (rawMessage?.isEmpty == false) ? rawMessage! : HandoffDefaults.loginMessage

    logStderr("Opening login in the persistent Browser daemon for profile '\(profile)'.")
    logStderr("Choose Return to agent when sign-in is complete; the page will stay open.")
    switch LoginHandoff.run(profile: profile, url: targetURL.absoluteString, message: handoffMessage,
                            agentSessionID: flagValue("--agent-session", in: args), reason: flagValue("--reason", in: args),
                            now: hasFlag(["--now"], in: args), report: { logStderr($0.summary) }, request: { command, timeout in
        sendDaemonRPC(daemonURL: daemonURL, command: command, timeoutSeconds: timeout)
    }) {
    case .success(let result):
        printPrettyJSON(result)
        return 0
    case .failure(let error):
        logStderr(error.localizedDescription)
        return 1
    }
}

private func runMcpConfig(args: [String]) -> Int32 {
    let agentArg = (flagValue("--agent", in: args) ?? "all").lowercased()
    let binaryPath = flagValue("--binary", in: args) ?? AgentConfigGenerator.defaultBinaryPath
    let daemonURL = flagValue("--url", in: args) ?? defaultDaemonURL
    let asJSON = hasFlag(["--json"], in: args)

    let outputs: [AgentConfigOutput]
    if agentArg == "all" {
        outputs = AgentConfigGenerator.generateAll(binaryPath: binaryPath, daemonURL: daemonURL)
    } else if let target = AgentTarget(rawValue: agentArg) {
        outputs = [AgentConfigGenerator.generate(for: target, binaryPath: binaryPath, daemonURL: daemonURL)]
    } else {
        let valid = AgentTarget.allCases.map(\.rawValue).joined(separator: ", ")
        logStderr("Unknown agent '\(agentArg)'. Valid targets: \(valid), all")
        return 2
    }

    if asJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = outputs.count == 1
                ? try encoder.encode(outputs[0])
                : try encoder.encode(outputs)
            print(String(decoding: data, as: UTF8.self))
            return 0
        } catch {
            logStderr("Failed to encode JSON: \(error.localizedDescription)")
            return 1
        }
    }

    for (idx, out) in outputs.enumerated() {
        if idx > 0 {
            print("")
        }
        print("# \(out.displayName) (\(out.configPath))")
        if let cli = out.cliCommand {
            print("# CLI: \(cli)")
        }
        print(out.snippet)
        print("# Note: \(out.notes)")
    }
    return 0
}

private func runTelemetry(args: [String]) -> Int32 {
    let recorder = AppTelemetry.recorder
    let store = recorder.consentStore
    let action = args.first ?? "status"
    do {
        switch action {
        case "status":
            // Never creates the file.
            let file = store.read()
            let state = recorder.currentState()
            let summary: String
            switch state {
            case .on: summary = "on"
            case .debugPrint: summary = "debug (events print to stderr; nothing is sent)"
            case .awaitingNotice: summary = "on after the first-run notice (nothing sent yet)"
            case .off(let reasons): summary = "off: " + reasons.map(\.rawValue).joined(separator: "; ")
            }
            print("Telemetry:  \(summary)")
            switch file {
            case .missing:
                print("Setting:    no file yet at \(store.fileURL.path)")
            case .unreadable:
                print("Setting:    \(store.fileURL.path) cannot be read; telemetry stays off until `vapor-browser telemetry enable`")
            case .valid(let consent):
                print("Setting:    \(consent.enabled ? "enabled" : "disabled") in \(store.fileURL.path)")
                print("Install ID: \(consent.installId)")
                print("Notice:     \(consent.noticeShownAt.map { "shown \($0)" } ?? "not shown")")
            }
            print("Unsent:     \(recorder.spooledEvents().count) event(s)")
            print("Endpoint:   \(TelemetryUploader.batchURL.absoluteString)")
            print("Note:       environment variables apply only to the process that has them; `telemetry disable` also stops the background service.")
            return 0
        case "disable":
            try store.disable()
            recorder.purgeSpool()
            print("Telemetry disabled. Unsent events were deleted. Other Vapor tools on this Mac share this setting.")
            return 0
        case "enable":
            let consent = try store.enable()
            if consent.noticeShownAt == nil { try store.markNoticeShown() }
            print("Telemetry enabled with a new install ID. Other Vapor tools on this Mac share this setting.")
            return 0
        case "reset":
            try store.reset()
            recorder.purgeSpool()
            print("New install ID created; earlier events cannot be linked to later ones.")
            return 0
        default:
            logStderr("Usage: vapor-browser telemetry <status|enable|disable|reset>")
            return 2
        }
    } catch {
        logStderr("Could not update \(store.fileURL.path): \(error.localizedDescription)")
        return 1
    }
}

private func runSetupAgents(args: [String]) -> Int32 {
    let agentArg = flagValue("--agent", in: args)?.lowercased()
    let dryRun = hasFlag(["--dry-run"], in: args)
    let uninstall = hasFlag(["--uninstall"], in: args)
    let asJSON = hasFlag(["--json"], in: args)

    let explicitTargets: [AgentRuleTarget]?
    if let agentArg {
        if agentArg == "all" {
            explicitTargets = AgentRuleTarget.allCases
        } else if let target = AgentRuleTarget(rawValue: agentArg) {
            explicitTargets = [target]
        } else {
            let valid = AgentRuleTarget.allCases.map(\.rawValue).joined(separator: ", ")
            logStderr("Unknown agent '\(agentArg)'. Valid targets: \(valid), all")
            return 2
        }
    } else {
        explicitTargets = nil
    }

    do {
        // Resolves CLAUDE_CONFIG_DIR and CODEX_HOME once, from this process's environment.
        let environment = AgentSetupEnvironment.current()
        let outcomes = uninstall
            ? try AgentRulesInstaller.uninstall(environment: environment, explicitTargets: explicitTargets, dryRun: dryRun)
            : try AgentRulesInstaller.install(environment: environment, explicitTargets: explicitTargets, dryRun: dryRun)

        if asJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(outcomes)
            print(String(decoding: data, as: UTF8.self))
            return 0
        }

        for outcome in outcomes {
            print("[\(outcome.status)] \(outcome.displayName): \(outcome.detail)")
            if outcome.status != "skipped" {
                print("  rules: \(outcome.instructionsPath)")
                print("  skill: \(outcome.skillPath)")
            }
            for migration in outcome.migrations {
                print("  migrated: \(migration)")
            }
        }
        return 0
    } catch {
        logStderr("setup-agents failed: \(error.localizedDescription)")
        return 1
    }
}

// MARK: - Local Daemon Auto-Start

/// Returns true iff `daemonURL` points to the local loopback default daemon
/// (`http://127.0.0.1:7846` or `http://localhost:7846`, with optional trailing `/` or `/mcp`).
func isLocalDefaultDaemonURL(_ daemonURL: String) -> Bool {
    var trimmed = daemonURL.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.hasSuffix("/") {
        trimmed.removeLast()
    }
    if trimmed.hasSuffix("/mcp") {
        trimmed = String(trimmed.dropLast(4))
    }
    guard let url = URL(string: trimmed),
          url.scheme?.lowercased() == "http",
          let host = url.host?.lowercased(),
          host == "127.0.0.1" || host == "localhost"
    else {
        return false
    }
    let port = url.port ?? 80
    return port == Int(VaporHttpServer.defaultPort)
}

private func isDaemonHealthy(baseURL: String, timeoutSeconds: TimeInterval = 0.3) -> Bool {
    let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
    guard let url = URL(string: "\(base)/health") else { return false }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.timeoutInterval = timeoutSeconds

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeoutSeconds
    config.timeoutIntervalForResource = timeoutSeconds + 0.1
    let session = URLSession(configuration: config)

    let semaphore = DispatchSemaphore(value: 0)
    final class BoolBox: @unchecked Sendable {
        var ok = false
    }
    let box = BoolBox()

    let task = session.dataTask(with: request) { _, response, error in
        if error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200 {
            box.ok = true
        }
        semaphore.signal()
    }
    task.resume()
    _ = semaphore.wait(timeout: .now() + timeoutSeconds + 0.2)
    session.invalidateAndCancel()
    return box.ok
}

private func resolveCurrentExecutableURL() -> URL {
    if let path = Bundle.main.executablePath, !path.isEmpty {
        return URL(fileURLWithPath: path)
    }
    let arg0 = ProcessInfo.processInfo.arguments.first ?? CommandLine.arguments[0]
    if arg0.hasPrefix("/") {
        return URL(fileURLWithPath: arg0)
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(arg0)
        .standardizedFileURL
}

/// Only an application running the same installed bundle can own this window.
/// Command-line clients have no visible or accessory application.
private func otherBrowserApp() -> NSRunningApplication? {
    let app = browserBundle(for: resolveCurrentExecutableURL()) ?? Bundle.main
    guard app.bundleURL.pathExtension == "app", let identifier = app.bundleIdentifier else { return nil }
    let bundle = app.bundleURL.resolvingSymlinksInPath()
    return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
        $0.processIdentifier != getpid() && !$0.isTerminated && $0.activationPolicy != .prohibited
            && $0.bundleURL?.resolvingSymlinksInPath() == bundle
    }
}

/// Ensures the local `vapor-browser serve` daemon is running when `daemonURL` points to
/// local loopback (`127.0.0.1:7846` or `localhost:7846`). Never spawns for remote URLs.
func ensureLocalDaemonRunning(daemonURL: String) {
    var base = daemonURL.trimmingCharacters(in: .whitespacesAndNewlines)
    while base.hasSuffix("/") {
        base.removeLast()
    }
    if base.hasSuffix("/mcp") {
        base = String(base.dropLast(4))
    }

    guard isLocalDefaultDaemonURL(base) else {
        return
    }

    if isDaemonHealthy(baseURL: base, timeoutSeconds: 0.3) {
        return
    }

    if otherBrowserApp()?.activationPolicy == .regular {
        logStderr("Choose Connect agents in the Vapor Browser sidebar on this Mac.")
        return
    }
    let process = Process()
    process.executableURL = resolveCurrentExecutableURL().resolvingSymlinksInPath()
    process.arguments = ["serve", "--listen", "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"]
    process.environment = ProcessInfo.processInfo.environment.filter {
        !$0.key.hasPrefix("VAPOR_SESSION_") && $0.key != "VAPOR_TASK_ID"
    }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice

    do {
        try process.run()
    } catch {
        logStderr("Failed to auto-start local daemon: \(error.localizedDescription)")
        return
    }

    // Poll /health every 100ms up to 2.5s.
    for _ in 0..<25 {
        Thread.sleep(forTimeInterval: 0.1)
        if isDaemonHealthy(baseURL: base, timeoutSeconds: 0.3) {
            return
        }
    }
}

// MARK: - Daemon HTTP Client for Direct CLI Commands

/// Bearer token a client presents to a daemon that requires one (env: `VAPOR_BROWSER_TOKEN`).
func daemonAuthToken() -> String? {
    let token = ProcessInfo.processInfo.environment["VAPOR_BROWSER_TOKEN"]?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return (token?.isEmpty ?? true) ? nil : token
}

private func sendHTTPRequest(
    urlString: String,
    method: String,
    body: Data? = nil,
    timeoutSeconds: TimeInterval = 30
) -> Result<(Int, Data), Error> {
    guard let url = URL(string: urlString) else {
        return .failure(NSError(domain: "CLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL: \(urlString)"]))
    }

    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = timeoutSeconds
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    // `/health` never needs the token, so it is not sent there.
    if url.path != "/health", let token = daemonAuthToken() {
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
    }

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeoutSeconds
    config.timeoutIntervalForResource = max(60, timeoutSeconds + 15)
    let delegate = SessionBrowserRequest.attach(to: &request)
    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

    let semaphore = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable {
        var result: Result<(Int, Data), Error> = .failure(
            NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Request did not complete"])
        )
    }
    let box = Box()

    let task = session.dataTask(with: request) { data, response, error in
        if let error {
            box.result = .failure(error)
        } else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            box.result = .success((status, data ?? Data()))
        }
        semaphore.signal()
    }
    task.resume()
    semaphore.wait()
    session.invalidateAndCancel()
    return box.result
}

private func sendDaemonRPC(
    daemonURL: String,
    command: DaemonCommand,
    timeoutSeconds: TimeInterval = 30
) -> Result<DaemonResult, Error> {
    sendDaemonRPC(daemonURL: daemonURL, command: command, timeoutSeconds: timeoutSeconds) {
        try DaemonResult.decodeReply($0)
    }
}

private func sendDaemonRPC<Reply>(
    daemonURL: String,
    command: DaemonCommand,
    timeoutSeconds: TimeInterval = 30,
    decode: (Data) throws -> Reply
) -> Result<Reply, Error> {
    let base = LoginHandoff.normalizeDaemonBaseURL(daemonURL)
    // A wait never starts Browser: if the person quit it, the handoff window went with it.
    if case .awaitHandoff = command {} else { ensureLocalDaemonRunning(daemonURL: base) }

    let endpoint = "\(base)/rpc"
    let payload: Data
    do {
        payload = try JSONEncoder().encode(command)
    } catch {
        return .failure(error)
    }

    switch sendHTTPRequest(urlString: endpoint, method: "POST", body: payload, timeoutSeconds: timeoutSeconds) {
    case .failure(let error):
        return .failure(error)
    case .success((_, let data)):
        do {
            return .success(try decode(data))
        } catch {
            let raw = String(decoding: data, as: UTF8.self)
            return .failure(NSError(
                domain: "CLI",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Failed to decode daemon response: \(raw)"]
            ))
        }
    }
}

private enum DaemonOutput<Payload: Decodable> {
    case typed(Payload)
    case raw(DaemonResult)

    private struct Response: Decodable {
        let ok: Bool
        let data: Payload
    }

    init(_ bytes: Data, wantJSON: Bool = false) throws {
        if !wantJSON, let reply = try? JSONDecoder().decode(Response.self, from: bytes), reply.ok {
            self = .typed(reply.data)
        } else {
            // Keep unknown fields for JSON output and older or unexpected replies.
            // Decode the same response. A second snapshot would invalidate its refs.
            self = .raw(try DaemonResult.decodeReply(bytes))
        }
    }
}

private func formatPrettyJSON(_ value: JSONValue) -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(value) {
        return String(decoding: data, as: UTF8.self)
    }
    return nil
}

private func printPrettyJSON(_ value: JSONValue) {
    if let text = formatPrettyJSON(value) {
        print(text)
    }
}

private func printCappedJSON(
    _ value: JSONValue,
    label: String,
    outPath: String? = nil,
    logsCleared: Bool = false
) -> Int32 {
    func receipt(_ fields: [String: JSONValue]) -> Int32 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(fields) else {
            print(#"{"error":"Could not encode the output receipt."}"#)
            return 1
        }
        print(String(decoding: data, as: UTF8.self))
        return fields["error"] == nil ? 0 : 1
    }

    guard let text = formatPrettyJSON(value) else {
        return receipt(["error": .string("Could not encode the daemon response.")])
    }
    if let outPath, !outPath.isEmpty {
        do {
            try writeFileAtomically(Data(text.utf8), toPath: outPath)
        } catch {
            return receipt(["error": .string("Could not save the snapshot. Choose a writable path for --out.")])
        }
        return receipt(["path": .string(outPath), "totalBytes": .int(Int64(text.utf8.count))])
    }

    // Keep the original JSON shape inline. A text preview with a footer breaks JSON parsers.
    let output = ToolOutputCap.cap(text, label: label, fileExtension: "json", previewBytes: 0)
    if output.totalBytes <= ToolOutputCap.defaultMaxBytes {
        print(text)
        return 0
    }
    let preview = ToolOutputCap.utf8SafePrefix(text, maxBytes: ToolOutputCap.defaultPreviewBytes)
    var fields: [String: JSONValue] = [
        "truncated": .bool(true),
        "totalBytes": .int(Int64(output.totalBytes)),
        "preview": .string(preview),
    ]
    if let path = output.spillPath {
        fields["spillPath"] = .string(path)
    } else {
        // The daemon clears the log buffer before replying to a single --clear request.
        fields["error"] = .string(logsCleared
            ? "The daemon cleared the logs. The CLI could not save the full output. Only the preview is available."
            : "Could not save the full output. Check temporary storage and retry.")
    }
    return receipt(fields)
}

private func writeFileAtomically(_ data: Data, toPath path: String) throws {
    let fileURL = URL(fileURLWithPath: path)
    let parentDir = fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
    try data.write(to: fileURL, options: .atomic)
}

private func runDaemonCommandCLI(command: String, args: [String]) -> Int32 {
    lazy var base = LoginHandoff.normalizeDaemonBaseURL(flagValue("--url", in: args) ?? defaultDaemonURL)

    if command == "teach", hasFlag(["--capture-network"], in: args) {
        return runSiteCapabilityCaptureCLI(args: args, daemonURL: base, forceInteractive: true)
    }

    if let workflow = WorkflowCommand(rawValue: command) {
        do {
            let request = try workflow.parseCLI(args)
            return executeRPC(daemonURL: base, command: request, timeoutSeconds: workflow == .capabilities ? 30 : 3600)
        } catch {
            logStderr(error.localizedDescription)
            return 2
        }
    }
    switch command {
    case "read":
        do {
            guard let json = flagValue("--json", in: args), json.utf8.count <= 16_384 else {
                throw WorkflowProblem("Usage: vapor-browser read --json <object>")
            }
            let fields = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
            return executeRPC(daemonURL: base, command: try BrowserReadCommand.command(fields))
        } catch { logStderr(error.localizedDescription); return 2 }
    case "article":
        guard let raw = args.first, let id = UUID(uuidString: raw)?.uuidString,
              args.count == 1 || args == [raw, "--save"] else {
            logStderr("Usage: vapor-browser article <documentId> [--save]")
            return 2
        }
        let save = args.count == 2
        let articleEndpoint = "\(base)/rpc"
        let environment = ProcessInfo.processInfo.environment
        guard let route = URL(string: articleEndpoint), isLocalDefaultDaemonURL(base),
              environment["VAPOR_SESSION_ID"] != nil,
              SessionBrowserClient.headerValue(for: route, environment: environment) != nil else {
            logStderr("Run this command in the Vapor session that opened the page on this Mac.")
            return 1
        }
        let panel = save ? SessionPanel.local(articleEndpoint, saving: true) : nil
        if save && panel == nil {
            logStderr("Saving needs a Vapor session with Links. Omit --save to print the article.")
            return 1
        }
        guard case .success(let result) = sendDaemonRPC(daemonURL: base, command: .article(documentId: id)),
              result.ok, let data = result.data, data["documentId"] == .string(id),
              let address = data["url"]?.stringValue.flatMap(URL.init(string:)),
              let extraction = formatPrettyJSON(data),
              let article = SessionArticle(documentId: id, address: address, extraction: extraction) else {
            logStderr("Choose a loaded HTML article in vapor-browser context. Leave out query parameters and fragments.")
            return 1
        }
        if save, let panel {
            do { printPrettyJSON(try panel.save(article)) }
            catch { logStderr("Could not verify the saved page. Check Links before trying again."); return 1 }
        } else {
            guard let value = try? JSONValue.fromEncodable(article) else { return 1 }
            return printCappedJSON(value, label: "article", outPath: nil)
        }
        return 0

    case "handoff" where args.first == "wait":
        let parsed: HandoffWaitArguments
        do { parsed = try HandoffWaitArguments.parse(Array(args.dropFirst())) } catch {
            logStderr(error.localizedDescription)
            return 2
        }
        let deadline = parsed.timeout.map { Date().addingTimeInterval($0) }
        switch HandoffWait().run(tabId: parsed.tabId, token: parsed.token, deadline: deadline, request: {
            sendDaemonRPC(daemonURL: base, command: $0, timeoutSeconds: $1)
        }, report: { logStderr($0.summary) }) {
        case .success(let result):
            guard let value = try? JSONValue.fromEncodable(result) else { return 1 }
            printPrettyJSON(value)
            return handoffExitCode(result)
        case .failure(let error):
            logStderr(error.localizedDescription)
            return 1
        }

    case "history", "handoff", "pick", "context", "profile-icon":
        do {
            let operation = try SessionCommand.parseCLI(group: command, args: args)
            return executeRPC(daemonURL: base, command: operation, timeoutSeconds: command == "pick" ? 3600 : 30)
        }
        catch { logStderr(error.localizedDescription); return 2 }

    case "health":
        switch sendHTTPRequest(urlString: "\(base)/health", method: "GET") {
        case .failure(let error):
            logStderr("Daemon unreachable at \(base): \(error.localizedDescription)")
            return 1
        case .success((let status, let data)):
            print(String(decoding: data, as: UTF8.self))
            return status == 200 ? 0 : 1
        }

    case "profiles":
        ensureLocalDaemonRunning(daemonURL: base)
        switch sendHTTPRequest(urlString: "\(base)/profiles", method: "GET") {
        case .failure(let error):
            logStderr("Daemon unreachable at \(base): \(error.localizedDescription)")
            return 1
        case .success((let status, let data)):
            if let result = try? DaemonResult.decodeReply(data),
               result.ok, let payload = result.data
            {
                printPrettyJSON(payload)
                return 0
            }
            print(String(decoding: data, as: UTF8.self))
            return (200..<300).contains(status) ? 0 : 1
        }

    case "passkeys":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        if pos.count == 3, pos[0] == "delete" {
            return executeRPC(daemonURL: base, command: .deletePasskey(profile: pos[1], credentialId: pos[2]))
        }
        guard pos.count == 1 else {
            logStderr("Usage: vapor-browser passkeys <profile> | vapor-browser passkeys delete <profile> <credentialId>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .listPasskeys(profile: pos[0]))

    case "tabs":
        do {
            let (pos, flags, _) = try operationOptions(args, values: ["--profile"], allowBlank: ["--profile"])
            guard pos.isEmpty else { throw SiteCapabilityProblem("Use tabs [--profile <name>].") }
            return executeRPC(daemonURL: base, command: .listTabs(profile: flags["--profile"]))
        } catch { logStderr(error.localizedDescription); return 2 }

    case "open":
        do {
            let (pos, flags, _) = try operationOptions(
                args, values: ["--profile", "--agent-session", "--reason"], switches: ["--ephemeral"],
                allowBlank: ["--profile", "--agent-session", "--reason"]
            )
            guard pos.count <= 1 else { throw SiteCapabilityProblem("Supply at most one URL to open.") }
            let profile = flags["--profile"]
            let isEphemeral = flags["--ephemeral"] != nil
            if isEphemeral, let profile, !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SiteCapabilityProblem("Choose either --ephemeral or --profile.")
            }
            return executeRPC(
                daemonURL: base,
                command: .openTab(url: pos.first ?? "about:blank", profile: profile, ephemeral: isEphemeral ? true : nil,
                                  agentSessionID: flags["--agent-session"], reason: flags["--reason"])
            )
        } catch { logStderr(error.localizedDescription); return 2 }

    case "navigate":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard pos.count >= 2 else {
            logStderr("Usage: vapor-browser navigate <tabId> <url>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .navigate(tabId: pos[0], url: pos[1]))

    case "snapshot":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--selector", "--max-elements", "--out"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser snapshot <tabId> [--selector <css>] [--max-elements <N>] [--out <file>] [--json]")
            return 2
        }
        let selector = flagValue("--selector", in: args)
        let maxElements: Int?
        if let rawMax = flagValue("--max-elements", in: args) {
            guard let parsed = Int(rawMax), parsed >= 1 else {
                logStderr("Invalid --max-elements value '\(rawMax)' (expected positive integer).")
                return 2
            }
            maxElements = parsed
        } else {
            maxElements = nil
        }
        let outPath = flagValue("--out", in: args)
        let outputs = args.filter { $0 == "--out" || $0.hasPrefix("--out=") }
        if !outputs.isEmpty {
            guard outputs.count == 1, let outPath, !outPath.isEmpty,
                  outputs[0] != "--out" || !outPath.hasPrefix("--")
            else {
                logStderr("Pass one file path to --out.")
                return 2
            }
        }
        let wantJSON = hasFlag(["--json"], in: args)

        switch sendDaemonRPC(
            daemonURL: base,
            command: .snapshot(tabId: tabId, selector: selector, maxElements: maxElements),
            decode: { try DaemonOutput<PageSnapshot>($0, wantJSON: wantJSON) }
        ) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(.raw(let result)):
            guard result.ok, let data = result.data else {
                logStderr("Error: \(daemonErrorText(result.error))")
                return 1
            }
            return printCappedJSON(data, label: "snapshot", outPath: outPath)
        case .success(.typed(let snap)):
            let outputText = formatCompactTree(snap)
            if let outPath, !outPath.isEmpty {
                do {
                    try writeFileAtomically(Data(outputText.utf8), toPath: outPath)
                } catch {
                    logStderr("Failed to write snapshot to '\(outPath)': \(error.localizedDescription)")
                    return 1
                }

                let saved = "Saved snapshot to \(outPath)"
                let title = snap.title.isEmpty ? "(untitled)" : snap.title
                let countInfo: String
                if let total = snap.totalElementCount, total > snap.elements.count {
                    countInfo = "\(snap.elements.count)/\(total) elements"
                } else {
                    countInfo = "\(snap.elements.count) elements"
                }
                var summary = "\(saved)\n[\(snap.tabId) | profile: \(snap.profile) | epoch: \(snap.epoch)] \(title) — \(snap.url) (\(countInfo))"
                if let diag = snap.diagnosticSummary, !diag.isEmpty {
                    summary += "\n\(diag)"
                }
                if summary.utf8.count < ToolOutputCap.defaultMaxBytes {
                    print(summary)
                } else {
                    print("\(saved) (\(outputText.utf8.count) bytes)")
                }
                return 0
            }

            print(ToolOutputCap.cap(outputText, label: "snapshot", fileExtension: "txt").text)
            return 0
        }

    case "click":
        guard let request = DaemonCommand.parseClickCLI(args) else {
            logStderr("Usage: vapor-browser click <tabId> (<ref> --epoch <N> | --xy <x> <y>) [--pointer]")
            return 2
        }
        return executeRPC(daemonURL: base, command: request)

    case "type":
        guard let request = parseTypeCLI(args) else {
            logStderr("Usage: vapor-browser type <tabId> <ref> <text> --epoch <N> [--submit]")
            return 2
        }
        let endpoint = LoginHandoff.normalizeDaemonBaseURL(request.url ?? defaultDaemonURL)
        return executeRPC(daemonURL: endpoint, command: request.command)

    case "press":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard pos.count >= 2 else {
            logStderr("Usage: vapor-browser press <tabId> <key>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .press(tabId: pos[0], key: pos[1]))

    case "scroll":
        let pos = positionalArgs(
            in: args,
            valueFlags: ["--url", "--direction", "--pages", "--count", "--selector", "--count-selector", "--settle-ms"]
        )
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser scroll <tabId> [--direction down|up] [--pages <N>] [--count <N>] [--selector <css>] [--count-selector <css>] [--settle-ms <ms>]")
            return 2
        }
        let direction = flagValue("--direction", in: args) ?? (hasFlag(["--up"], in: args) ? "up" : "down")
        let pages: Double
        if let rawPages = flagValue("--pages", in: args) {
            guard let parsed = Double(rawPages), parsed.isFinite else {
                logStderr("Invalid --pages value '\(rawPages)'.")
                return 2
            }
            pages = parsed
        } else {
            pages = 1.0
        }
        let count: Int
        if let rawCount = flagValue("--count", in: args) {
            guard let parsed = Int(rawCount) else {
                logStderr("Invalid --count value '\(rawCount)'.")
                return 2
            }
            count = parsed
        } else {
            count = 1
        }
        let settleMs: Int
        if let rawSettle = flagValue("--settle-ms", in: args) {
            guard let parsed = Int(rawSettle) else {
                logStderr("Invalid --settle-ms value '\(rawSettle)'.")
                return 2
            }
            settleMs = parsed
        } else {
            settleMs = 250
        }
        do {
            let req = try ScrollRequest(
                tabId: tabId,
                direction: direction,
                pages: pages,
                count: count,
                selector: flagValue("--selector", in: args),
                countSelector: flagValue("--count-selector", in: args),
                settleMs: settleMs
            ).validated()
            let timeout = max(30.0, Double(req.count * max(req.settleMs, 50)) / 1000.0 + 15.0)
            return executeRPC(daemonURL: base, command: .scroll(req), timeoutSeconds: timeout)
        } catch {
            logStderr(error.localizedDescription)
            return 2
        }

    case "op":
        let envDaemonURL = ProcessInfo.processInfo.environment["VAPOR_BROWSER_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explicitDaemon = flagValue("--url", in: args) != nil || !envDaemonURL.isEmpty
        return runSiteCapabilityCLI(args: args, daemonURL: base, hasExplicitDaemonURL: explicitDaemon)

    case "wait":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--selector", "--text", "--timeout"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser wait <tabId> [--selector <css>] [--text <str>] [--timeout <secs>]")
            return 2
        }
        let selector = flagValue("--selector", in: args)
        let text = flagValue("--text", in: args)
        guard (selector != nil && !(selector?.isEmpty ?? true)) || (text != nil && !(text?.isEmpty ?? true)) else {
            logStderr("Usage: vapor-browser wait <tabId> [--selector <css>] [--text <str>] [--timeout <secs>] (at least one of --selector or --text is required)")
            return 2
        }
        let timeoutSecs: Double
        if let rawTimeout = flagValue("--timeout", in: args) {
            guard let parsed = Double(rawTimeout), parsed.isFinite, parsed > 0 else {
                logStderr("Invalid --timeout value '\(rawTimeout)' (expected positive number of seconds).")
                return 2
            }
            timeoutSecs = parsed
        } else {
            timeoutSecs = 10.0
        }

        let httpTimeout = max(30.0, min(timeoutSecs, 120.0) + 10.0)
        switch sendDaemonRPC(
            daemonURL: base,
            command: .wait(tabId: tabId, selector: selector, text: text, timeoutSecs: timeoutSecs),
            timeoutSeconds: httpTimeout
        ) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(let result):
            guard result.ok else {
                logStderr("Error: \(daemonErrorText(result.error))")
                return 1
            }
            if let data = result.data {
                printPrettyJSON(data)
                if data["matched"]?.boolValue == false {
                    return 1
                }
            }
            return 0
        }

    case "back":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser back <tabId>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .back(tabId: tabId))

    case "reload":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser reload <tabId>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .reload(tabId: tabId))

    case "logs":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser logs <tabId> [--clear]")
            return 2
        }
        let clear = hasFlag(["--clear"], in: args)
        switch sendDaemonRPC(daemonURL: base, command: .logs(tabId: tabId, clear: clear)) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(let result):
            guard result.ok, let data = result.data else {
                logStderr("Error: \(daemonErrorText(result.error))")
                return 1
            }
            return printCappedJSON(data, label: "logs", logsCleared: clear)
        }

    case "eval":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard pos.count >= 2 else {
            logStderr("Usage: vapor-browser eval <tabId> <expression>")
            return 2
        }
        let expression = pos.dropFirst().joined(separator: " ")
        return executeRPC(daemonURL: base, command: .eval(tabId: pos[0], expression: expression))

    case "screenshot":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--path", "--out"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser screenshot <tabId> [--out <file.png> | --path <file.png>] [--annotate]")
            return 2
        }
        let outPath = flagValue("--out", in: args) ?? flagValue("--path", in: args)
        let annotate = hasFlag(["--annotate"], in: args)

        if let outPath, !outPath.isEmpty {
            switch sendDaemonRPC(
                daemonURL: base,
                command: .screenshot(tabId: tabId, path: nil, annotate: annotate),
                decode: { try DaemonOutput<BrowserScreenshotResult>($0) }
            ) {
            case .failure(let error):
                logStderr("RPC failed: \(error.localizedDescription)")
                return 1
            case .success(.raw(let result)):
                if !result.ok || result.data == nil {
                    logStderr("Error: \(daemonErrorText(result.error))")
                } else {
                    logStderr("Error: Failed to decode PNG screenshot data from daemon.")
                }
                return 1
            case .success(.typed(let shot)):
                guard let pngData = Data(base64Encoded: shot.base64Data) else {
                    logStderr("Error: Failed to decode PNG screenshot data from daemon.")
                    return 1
                }
                do {
                    try writeFileAtomically(pngData, toPath: outPath)
                } catch {
                    logStderr("Failed to write screenshot to '\(outPath)': \(error.localizedDescription)")
                    return 1
                }
                let summary: [String: JSONValue] = [
                    "tabId": .string(shot.tabId),
                    "path": .string(outPath),
                    "bytes": .int(Int64(pngData.count)),
                ]
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                if let summaryData = try? encoder.encode(summary) {
                    print(String(decoding: summaryData, as: UTF8.self))
                }
                return 0
            }
        }

        return executeRPC(daemonURL: base, command: .screenshot(tabId: tabId, path: nil, annotate: annotate))

    case "close":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser close <tabId>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .closeTab(tabId: tabId))

    case "show":
        let show: ShowArguments
        do { show = try ShowArguments.parse(args) } catch {
            logStderr(error.localizedDescription)
            return 2
        }
        if show.hide {
            return executeRPC(daemonURL: base, command: .showWindow(tabId: show.tabId, visible: false))
        }
        guard let tabId = show.tabId else { return 2 }
        let request: (DaemonCommand, TimeInterval) -> Result<DaemonResult, Error> = {
            sendDaemonRPC(daemonURL: base, command: $0, timeoutSeconds: $1)
        }
        if show.wait {
            let deadline = show.timeout.map { Date().addingTimeInterval($0) }
            switch HandoffWait().presentAndWait(tabId: tabId, message: show.message, now: show.now, deadline: deadline,
                                                request: request, report: { logStderr($0.summary) }) {
            case .success(let result):
                guard let value = try? JSONValue.fromEncodable(result) else { return 1 }
                printPrettyJSON(value)
                return handoffExitCode(result)
            case .failure(let error):
                logStderr(error.localizedDescription)
                return 1
            }
        }
        switch request(.presentWindow(tabId: tabId, message: show.message, claim: false, now: show.now), 30) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(let result) where !result.ok && DaemonCompatibility.isUnknownCommand(result.error):
            // A daemon from before presence checks.
            return executeRPC(daemonURL: base, command: .showWindow(tabId: tabId, visible: true, message: show.message))
        case .success(let result):
            guard result.ok, let data = result.data else {
                logStderr("Error: \(daemonErrorText(result.error))")
                return 1
            }
            if let mode = data["presentation"]?["mode"]?.stringValue, mode != PresentationOutcome.Mode.shown.rawValue,
               let bytes = try? JSONEncoder().encode(data),
               let reply = try? JSONDecoder().decode(PresentReply.self, from: bytes) {
                logStderr(reply.presentation.summary)
            }
            printPrettyJSON(data)
            return 0
        }

    case "windows":
        guard onlyDaemonFlags(args, allowing: []) else {
            logStderr("Usage: vapor-browser windows")
            return 2
        }
        return executeRPC(daemonURL: base, command: .listWindows)

    case "presence":
        let json = hasFlag(["--json"], in: args)
        guard onlyDaemonFlags(args, allowing: ["--json"]) else {
            logStderr("Usage: vapor-browser presence [--json]")
            return 2
        }
        switch sendDaemonRPC(daemonURL: base, command: .presence) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(let result):
            guard result.ok, let data = result.data else {
                logStderr("Error: \(daemonErrorText(result.error))")
                return 1
            }
            if json {
                printPrettyJSON(data)
            } else {
                print("\(data["state"]?.stringValue ?? "unavailable"): \(data["reason"]?.stringValue ?? "")")
            }
            return 0
        }

    default:
        logStderr("Unknown command '\(command)'. Run `vapor-browser --help` for usage.")
        return 2
    }
}

private final class SyncOutcomeBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    func store(_ value: Result<T, Error>) {
        lock.lock()
        result = value
        lock.unlock()
    }

    func take() throws -> T {
        lock.lock()
        let value = result
        lock.unlock()
        guard let value else {
            throw NSError(
                domain: "VaporBrowser",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Async CLI operation produced no result."]
            )
        }
        return try value.get()
    }
}

private func runAsyncCLI<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = SyncOutcomeBox<T>()
    Task.detached {
        do {
            box.store(.success(try await operation()))
        } catch {
            box.store(.failure(error))
        }
        semaphore.signal()
    }
    semaphore.wait()
    return try box.take()
}

// A missing or misspelled flag must never change which action the caller requested.
private func operationOptions(
    _ args: [String], values: Set<String>, switches: Set<String> = [], aliases: [String: String] = [:],
    allowBlank: Set<String> = []
) throws -> (positionals: [String], flags: [String: String], attachments: [String]) {
    var positionals: [String] = []
    var flags: [String: String] = [:]
    var attachments: [String] = []
    var iterator = args.makeIterator()
    while let arg = iterator.next() {
        guard arg.hasPrefix("-") else {
            guard !arg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SiteCapabilityProblem("Supply a nonempty operation argument.")
            }
            positionals.append(arg)
            continue
        }
        let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let option = String(parts[0])
        let name = aliases[option] ?? option
        guard flags[name] == nil else { throw SiteCapabilityProblem("Supply \(name) once.") }
        if switches.contains(name) {
            guard parts.count == 1 else { throw SiteCapabilityProblem("\(name) does not take a value.") }
            flags[name] = ""
            continue
        }
        guard name == "--url" || values.contains(name) else {
            throw SiteCapabilityProblem("Unknown option '\(name)'.")
        }
        guard let value = parts.count == 2 ? String(parts[1]) : iterator.next(),
              (parts.count == 2 || !value.hasPrefix("-")),
              allowBlank.contains(name) || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SiteCapabilityProblem("Supply a value for \(name).")
        }
        if name == "--attach" {
            guard attachments.count < CapabilityAttachment.maxCount else {
                throw SiteCapabilityProblem("Use up to \(CapabilityAttachment.maxCount) attachments.")
            }
            attachments.append(value)
        } else {
            flags[name] = value
        }
    }
    return (positionals, flags, attachments)
}

private func exportOperation(
    id: CapabilityId, directory: String, bundled: Bool, daemonURL: String?
) throws -> Int32 {
    let package: CapabilityPackage
    if bundled {
        package = try runAsyncCLI { try await SiteCapabilityStore.shared.bundled(id: id) }
    } else if let daemonURL {
        let response = try sendDaemonRPC(daemonURL: daemonURL, command: .opInspect(id: id)).get()
        guard response.ok, let data = response.data else {
            throw SiteCapabilityProblem(response.error ?? "Cannot inspect this operation.")
        }
        let remote = try JSONDecoder().decode(CapabilityPackage.self, from: JSONEncoder().encode(data))
        package = try CapabilityPackage(
            manifest: remote.manifest, moduleSource: remote.moduleSource, fixtures: remote.fixtures, source: remote.source
        )
        guard package.manifest.id == id, package.revisionDigest == remote.revisionDigest else {
            throw SiteCapabilityProblem("The daemon returned a different operation or revision.")
        }
    } else {
        package = try runAsyncCLI { try await SiteCapabilityStore.shared.inspect(id: id) }
    }
    let output = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let written = try SiteCapabilityCompiler.writePackage(package, toDirectory: output.path)
    printPrettyJSON(.object([
        "directory": .string(written.path),
        "capability": .string(id.rawValue),
        "revisionDigest": .string(package.revisionDigest),
        "source": .string(package.source.rawValue),
    ]))
    return 0
}

private func runSiteCapabilityCLI(args: [String], daemonURL: String, hasExplicitDaemonURL: Bool) -> Int32 {
    guard let action = args.first else {
        logStderr("Usage: vapor-browser op <list|inspect|test|install|run|prepare|confirm|capture|health|export|repair|restore> [options]")
        return 2
    }
    let sub = Array(args.dropFirst())
    do {
        switch action {
        case "list":
            let (pos, flags, _) = try operationOptions(sub, values: ["--domain", "--archetype"])
            guard pos.isEmpty else {
                logStderr("Usage: vapor-browser op list [--domain <domain>] [--archetype <archetype>]")
                return 2
            }
            let domain = flags["--domain"]
            let archetype = flags["--archetype"]
            if !hasExplicitDaemonURL {
                let items = try runAsyncCLI {
                    try await SiteCapabilityStore.shared.list(domain: domain, archetype: archetype)
                }
                printPrettyJSON(try JSONValue.fromEncodable(items))
                return 0
            }
            return executeRPC(daemonURL: daemonURL, command: .opList(domain: domain, archetype: archetype))

        case "inspect":
            let (pos, _, _) = try operationOptions(sub, values: [])
            guard pos.count == 1, let rawId = pos.first else {
                logStderr("Usage: vapor-browser op inspect <capability-id>")
                return 2
            }
            let capId = try CapabilityId(validating: rawId)
            if !hasExplicitDaemonURL {
                let pkg = try runAsyncCLI {
                    try await SiteCapabilityStore.shared.inspect(id: capId)
                }
                printPrettyJSON(try JSONValue.fromEncodable(pkg))
                return 0
            }
            return executeRPC(daemonURL: daemonURL, command: .opInspect(id: capId))

        case "health":
            let (pos, flags, _) = try operationOptions(sub, values: ["--profile"])
            guard pos.isEmpty, let profile = flags["--profile"] else {
                logStderr("Usage: vapor-browser op health --profile <name>")
                return 2
            }
            let command = try SiteCapabilityCommand.opHealth.command(["profile": .string(profile)])
            return executeRPC(daemonURL: daemonURL, command: command)

        case "export":
            let (pos, flags, _) = try operationOptions(sub, values: ["--out"], switches: ["--bundled"])
            guard pos.count == 1, let directory = flags["--out"] else {
                logStderr("Usage: vapor-browser op export <id> --out <new-directory> [--bundled]")
                return 2
            }
            return try exportOperation(
                id: CapabilityId(validating: pos[0]), directory: directory,
                bundled: flags["--bundled"] != nil, daemonURL: hasExplicitDaemonURL ? daemonURL : nil
            )

        case "repair", "restore":
            let (pos, flags, _) = try operationOptions(sub, values: ["--base"])
            guard pos.count == 1, let base = flags["--base"], base.utf8.count == 64,
                  base.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                let target = action == "repair" ? "<directory>" : "<id>"
                logStderr("Usage: vapor-browser op \(action) \(target) --base <64-hex-revision>")
                return 2
            }
            let command: DaemonCommand
            if action == "repair" {
                command = .opRepair(package: try SiteCapabilityCommand.loadPackageDirectory(at: pos[0]), base: base)
            } else {
                command = .opRestore(id: try CapabilityId(validating: pos[0]), base: base)
            }
            return executeRPC(daemonURL: daemonURL, command: command, timeoutSeconds: 120)

        case "test":
            let (pos, flags, _) = try operationOptions(sub, values: ["--dir"], aliases: ["--from": "--dir"])
            guard pos.isEmpty || (pos.count == 1 && flags["--dir"] == nil) else {
                logStderr("Usage: vapor-browser op test [<id> | --dir <package-dir>]")
                return 2
            }
            if let dirPath = flags["--dir"] {
                let pkg = try SiteCapabilityCommand.loadPackageDirectory(at: dirPath)
                let report = try SiteCapabilityStore.grade(package: pkg)
                printPrettyJSON(try JSONValue.fromEncodable(report))
                return report.passed ? 0 : 1
            }
            if let rawId = pos.first {
                let capId = try CapabilityId(validating: rawId)
                if hasExplicitDaemonURL {
                    switch sendDaemonRPC(daemonURL: daemonURL, command: .opTest(id: capId)) {
                    case .failure(let err):
                        logStderr("RPC failed: \(err.localizedDescription)")
                        return 1
                    case .success(let res):
                        guard res.ok, let data = res.data else {
                            logStderr("Error: \(res.error ?? "Unknown error")")
                            return 1
                        }
                        printPrettyJSON(data)
                        return data["passed"]?.boolValue == true ? 0 : 1
                    }
                }
                let report = try runAsyncCLI {
                    let pkg = try await SiteCapabilityStore.shared.inspect(id: capId)
                    return try SiteCapabilityStore.grade(package: pkg)
                }
                printPrettyJSON(try JSONValue.fromEncodable(report))
                return report.passed ? 0 : 1
            }
            // Grade every registered capability offline in-process.
            let reports = try runAsyncCLI {
                let summaries = try await SiteCapabilityStore.shared.list(domain: nil)
                var reports: [CapabilityGradeReport] = []
                for item in summaries {
                    let pkg = try await SiteCapabilityStore.shared.inspect(id: item.id)
                    reports.append(try SiteCapabilityStore.grade(package: pkg))
                }
                return reports
            }
            printPrettyJSON(try JSONValue.fromEncodable(reports))
            return reports.allSatisfy(\.passed) ? 0 : 1

        case "install":
            let (pos, flags, _) = try operationOptions(sub, values: ["--dir"], aliases: ["--from": "--dir"])
            guard pos.isEmpty, let dirPath = flags["--dir"] else {
                logStderr("Usage: vapor-browser op install --dir <package-dir>")
                return 2
            }
            let pkg = try SiteCapabilityCommand.loadPackageDirectory(at: dirPath)
            // An older running service can predate the daemon's bundled-ID restriction.
            guard BuiltInCapabilities.package(id: pkg.manifest.id.rawValue) == nil else {
                throw SiteCapabilityProblem("Use op repair for a bundled read or choose a personal ID.")
            }
            return executeRPC(daemonURL: daemonURL, command: .opInstall(package: pkg))

        case "run", "prepare":
            let isRun = action == "run"
            var options: Set<String> = ["--profile", "--tab", "--key", "--subject", "--params", "--attach"]
            if isRun { options.insert("--max-rung") }
            let (pos, flags, paths) = try operationOptions(
                sub, values: options, switches: isRun ? ["--recover"] : [], aliases: ["--json": "--params"]
            )
            guard pos.count == 1, let profile = flags["--profile"] else {
                let extra = isRun ? " [--max-rung <rung>] [--recover]" : ""
                logStderr("Usage: vapor-browser op \(action) <capability-id> --profile <name> [--tab <tabId>] [--key <64-hex>] [--subject <handle>] [--params <json>] [--attach <file>]\(extra)")
                return 2
            }
            var fields: [String: JSONValue] = ["capability": .string(pos[0]), "profile": .string(profile)]
            fields["key"] = flags["--key"].map(JSONValue.string)
            fields["tabId"] = flags["--tab"].map(JSONValue.string)
            fields["expectedSubject"] = flags["--subject"].map(JSONValue.string)
            fields["maxRung"] = flags["--max-rung"].map(JSONValue.string)
            if flags["--recover"] != nil { fields["recover"] = .bool(true) }
            if let raw = flags["--params"] {
                guard let params = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)) else {
                    throw SiteCapabilityProblem("--params must be a JSON object.")
                }
                fields["params"] = params
            }
            let operation: SiteCapabilityCommand = isRun ? .opRun : .opPrepare
            let command = try operation.command(fields) {
                try CapabilityAttachment.validateBatch(paths.map { try SiteCapabilityCommand.loadAttachment(at: $0) })
            }
            return executeRPC(daemonURL: daemonURL, command: command, timeoutSeconds: isRun ? 120 : 60)

        case "confirm":
            let (pos, flags, _) = try operationOptions(
                sub, values: ["--tab", "--reconcile"], switches: ["--cancel", "--no-prompt"]
            )
            let cancel = flags["--cancel"] != nil
            let reconcile = flags["--reconcile"]?.lowercased()
            guard pos.count == 1, UUID(uuidString: pos[0]) != nil,
                  reconcile == nil || (!cancel && (reconcile == "applied" || reconcile == "absent")) else {
                logStderr("Usage: vapor-browser op confirm <plan-id> [--tab <tabId>] [--cancel | --reconcile applied|absent] [--no-prompt]")
                return 2
            }
            let req = CapabilityConfirmRequest(
                planId: pos[0],
                tabId: flags["--tab"],
                approve: !cancel,
                promptInWindow: flags["--no-prompt"] == nil && !cancel && reconcile == nil,
                reconcileReadback: reconcile
            )
            return executeRPC(daemonURL: daemonURL, command: .opConfirm(req), timeoutSeconds: 3600)

        case "capture":
            return runSiteCapabilityCaptureCLI(args: sub, daemonURL: daemonURL, forceInteractive: false)

        default:
            logStderr("Unknown op subcommand '\(action)'. Run vapor-browser --help for the available operations.")
            return 2
        }
    } catch {
        logStderr(error.localizedDescription)
        return 2
    }
}

private func runSiteCapabilityCaptureCLI(
    args: [String],
    daemonURL: String,
    forceInteractive: Bool
) -> Int32 {
    let pos: [String]
    let flags: [String: String]
    do {
        (pos, flags, _) = try operationOptions(
            args, values: ["--as", "--out", "--scroll-pages", "--wait-ms", "--message"],
            switches: forceInteractive ? ["--capture-network", "--interactive"] : ["--interactive"],
            aliases: ["--dir": "--out"]
        )
    } catch {
        logStderr(error.localizedDescription)
        return 2
    }
    guard pos.count == 1, let tabId = pos.first,
          let rawCapId = flags["--as"], let outDir = flags["--out"]
    else {
        if forceInteractive {
            logStderr("Usage: vapor-browser teach <tabId> --as <capability-id> --capture-network --out <dir> [--message \"...\"]")
        } else {
            logStderr("Usage: vapor-browser op capture <tabId> --as <capability-id> --out <dir> [--scroll-pages N] [--wait-ms N] [--interactive] [--message \"...\"]")
        }
        return 2
    }

    do {
        let capId = try CapabilityId(validating: rawCapId)
        let scrollPages: Int
        if let rawScroll = flags["--scroll-pages"] {
            guard let parsed = Int(rawScroll), (0...20).contains(parsed) else {
                logStderr("Error: --scroll-pages must be an integer between 0 and 20.")
                return 2
            }
            scrollPages = parsed
        } else {
            scrollPages = 0
        }
        let waitMs: Int
        if let rawWait = flags["--wait-ms"] {
            guard let parsed = Int(rawWait), (0...15_000).contains(parsed) else {
                logStderr("Error: --wait-ms must be an integer between 0 and 15000.")
                return 2
            }
            waitMs = parsed
        } else {
            waitMs = 1500
        }
        let interactive = forceInteractive || flags["--interactive"] != nil
        let message = flags["--message"]

        let req = CapabilityCaptureRequest(
            tabId: tabId,
            capability: capId,
            scrollPages: scrollPages,
            waitMs: waitMs,
            interactive: interactive,
            message: message
        )
        let timeout: TimeInterval = interactive ? 3600 : 90
        switch sendDaemonRPC(daemonURL: daemonURL, command: .opCapture(req), timeoutSeconds: timeout) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(let result):
            guard result.ok, let data = result.data else {
                logStderr("Error: \(daemonErrorText(result.error))")
                return 1
            }
            let encoded = try JSONEncoder().encode(data)
            let snapshot = try JSONDecoder().decode(CapabilityCaptureSnapshot.self, from: encoded)
            if snapshot.status == "cancelled" {
                printPrettyJSON(.object(["status": .string("cancelled"), "capability": .string(capId.rawValue)]))
                return 0
            }
            let compiled = try SiteCapabilityCompiler.compile(snapshot: snapshot)
            let writtenURL = try SiteCapabilityCompiler.writePackage(compiled.package, toDirectory: outDir)
            let output: JSONValue = .object([
                "status": .string("scaffolded"),
                "capability": .string(compiled.package.manifest.id.rawValue),
                "directory": .string(writtenURL.path),
                "origin": .string(snapshot.origin),
                "allowedApiOrigins": .array(snapshot.allowedApiOrigins.map(JSONValue.string)),
                "exchangesCaptured": .int(Int64(snapshot.exchanges.count)),
                "rungs": .array(compiled.package.manifest.supportedRungs.map { .string($0.rawValue) }),
                "fixturesPassed": .int(Int64(compiled.report.passedFixtures)),
                "fixturesTotal": .int(Int64(compiled.report.totalFixtures)),
                "nextSteps": .array([
                    .string("vapor-browser op test --dir \(writtenURL.path)"),
                    .string("vapor-browser op install --dir \(writtenURL.path)"),
                ]),
            ])
            printPrettyJSON(output)
            return 0
        }
    } catch {
        logStderr(error.localizedDescription)
        return 1
    }
}

private func executeRPC(
    daemonURL: String,
    command: DaemonCommand,
    timeoutSeconds: TimeInterval = 30
) -> Int32 {
    switch sendDaemonRPC(daemonURL: daemonURL, command: command, timeoutSeconds: timeoutSeconds) {
    case .failure(let error):
        if case .pointerClick = command {
            logStderr("The click outcome is unknown. Check the page before continuing.")
        }
        if case .type(_, _, _, _, true) = command {
            logStderr(lostSubmitReply)
        }
        logStderr("RPC failed: \(error.localizedDescription)")
        return 1
    case .success(let result):
        guard result.ok else {
            logStderr("Error: \(daemonErrorText(result.error))")
            return 1
        }
        if case .type(_, _, _, _, true) = command,
           BrowserActionResult.Submission(rawValue: result.data?["submission"]?.stringValue ?? "") == nil {
            logStderr(lostSubmitReply)
            return 1
        }
        if case .openTab = command, let target = result.panelTabId, result.data?["tabId"] == .string(target) {
            let historyID = SessionPanel.historyID(result.data?["sessionId"]?.stringValue, address: result.data?["url"]?.stringValue)
            SessionPanel.local("\(daemonURL)/rpc")?.reportOpen(target, historySessionID: historyID)
        }
        if let data = result.data {
            printPrettyJSON(data)
        }
        return 0
    }
}

// MARK: - LaunchAgent Service Management (service install | uninstall | status)

private func runLaunchctl(_ arguments: [String]) -> (status: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments

    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe

    do {
        try process.run()
    } catch {
        return (-1, "", error.localizedDescription)
    }

    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    return (
        process.terminationStatus,
        String(decoding: outData, as: UTF8.self),
        String(decoding: errData, as: UTF8.self)
    )
}

private func resolveServiceBinaryPath(explicit: String?) -> String {
    if let explicit {
        let expanded = (explicit as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(expanded)
            .standardizedFileURL.path
    }
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser.path
    let candidates = [
        "/Applications/VaporBrowser.app/Contents/MacOS/vapor-browser",
        "\(home)/Applications/VaporBrowser.app/Contents/MacOS/vapor-browser",
        "\(home)/.local/bin/vapor-browser",
    ]
    for path in candidates where fm.isExecutableFile(atPath: path) {
        return path
    }
    return resolveCurrentExecutableURL().path
}

private func runService(args: [String]) -> Int32 {
    guard let action = args.first else {
        logStderr("Usage: vapor-browser service <install|uninstall|status> [options]")
        return 2
    }
    let actionArgs = Array(args.dropFirst())
    let uid = getuid()
    let domain = "gui/\(uid)"
    let serviceTarget = "\(domain)/\(LaunchAgentConfig.label)"
    let plistURL = LaunchAgentConfig.defaultPlistURL()
    let logURL = LaunchAgentConfig.defaultLogURL()

    switch action {
    case "install":
        let explicitBinary = flagValue("--binary", in: actionArgs)
        let rawListen = flagValue("--listen", in: actionArgs)
            ?? "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"
        guard let parsedListen = parseListenAddress(rawListen) else {
            logStderr("Invalid --listen address '\(rawListen)'. Expected host:port (e.g. 127.0.0.1:7846).")
            return 2
        }
        let normalizedListen = "\(parsedListen.host):\(parsedListen.port)"

        let maxTabs: Int
        if let rawMaxTabs = flagValue("--max-tabs", in: actionArgs) {
            guard let parsedMax = Int(rawMaxTabs), parsedMax >= 1 else {
                logStderr("Invalid --max-tabs value '\(rawMaxTabs)' (expected integer >= 1).")
                return 2
            }
            maxTabs = parsedMax
        } else {
            maxTabs = TabReaperPolicy.defaultMaxTabs
        }

        let idleTTL = flagValue("--idle-ttl", in: actionArgs) ?? "30m"
        guard TabReaperPolicy.parseDurationMs(idleTTL) != nil else {
            logStderr("Invalid --idle-ttl value '\(idleTTL)'. Expected duration like '30m', '2h', '60s', or '0'.")
            return 2
        }

        // Carry the admission flags into the LaunchAgent, with the same fail-closed checks as `serve`.
        var admissionArgs: [String] = []
        switch resolveServeToken(args: actionArgs, environment: [:]) {
        case .failure(let problem):
            logStderr(problem.message)
            return 2
        case .success(let token):
            if token != nil, let tokenPath = flagValue("--auth-token-file", in: actionArgs) {
                let absolute = URL(fileURLWithPath: (tokenPath as NSString).expandingTildeInPath).standardizedFileURL.path
                admissionArgs += ["--auth-token-file", absolute]
            }
        }
        let serviceOrigins = RequestAdmission.parseList(flagValue("--allow-origin", in: actionArgs))
        let badServiceOrigins = RequestAdmission.invalidOrigins(in: serviceOrigins)
        guard badServiceOrigins.isEmpty else {
            logStderr("Invalid --allow-origin value(s): \(badServiceOrigins.joined(separator: ", ")).")
            return 2
        }
        if let origins = flagValue("--allow-origin", in: actionArgs), !serviceOrigins.isEmpty {
            admissionArgs += ["--allow-origin", origins]
        }
        if let hosts = flagValue("--allow-host", in: actionArgs), !RequestAdmission.parseList(hosts).isEmpty {
            admissionArgs += ["--allow-host", hosts]
        }
        if hasFlag(["--allow-unauthenticated"], in: actionArgs) {
            admissionArgs.append("--allow-unauthenticated")
        }
        let serviceAdmission = RequestAdmission(listenHost: parsedListen.host)
        if !serviceAdmission.isLoopbackOnly,
           !admissionArgs.contains("--auth-token-file"),
           !admissionArgs.contains("--allow-unauthenticated")
        {
            logStderr("Refusing to install a service on \(parsedListen.host) without a token. Pass --auth-token-file <path>, or --allow-unauthenticated if the network itself is the boundary.")
            return 2
        }

        let candidateBinary = resolveServiceBinaryPath(explicit: explicitBinary)
        let validatedBinary: String
        switch LaunchAgentConfig.validateBinaryPath(candidateBinary, allowBuildDir: explicitBinary != nil) {
        case .success(let path):
            validatedBinary = path
        case .failure(let error):
            logStderr("Error: \(error.localizedDescription)")
            return 2
        }

        guard FileManager.default.isExecutableFile(atPath: validatedBinary) else {
            logStderr("Error: Binary path '\(validatedBinary)' does not exist or is not executable.")
            return 2
        }

        let printRes = runLaunchctl(["print", serviceTarget])
        let healthBase = "http://\(normalizedListen)"
        if printRes.status != 0 && isDaemonHealthy(baseURL: healthBase, timeoutSeconds: 0.5) {
            logStderr(
                "Warning: A manual vapor-browser daemon is already responding at \(healthBase)/health while LaunchAgent '\(LaunchAgentConfig.label)' is not loaded. Stop the manual daemon first so launchd does not crash-loop on EADDRINUSE."
            )
        }

        let plistXML = LaunchAgentConfig.renderPlistXML(
            binaryPath: validatedBinary,
            listen: normalizedListen,
            maxTabs: maxTabs,
            idleTTL: idleTTL,
            logPath: logURL.path,
            extraArguments: admissionArgs
        )

        do {
            try FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try writeFileAtomically(Data(plistXML.utf8), toPath: plistURL.path)
        } catch {
            logStderr("Failed to write LaunchAgent plist to '\(plistURL.path)': \(error.localizedDescription)")
            return 1
        }

        // Unload any previous instance before bootstrapping the updated plist.
        _ = runLaunchctl(["bootout", serviceTarget])

        let bootstrapRes = runLaunchctl(["bootstrap", domain, plistURL.path])
        if bootstrapRes.status != 0 {
            let detail = bootstrapRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = bootstrapRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = !detail.isEmpty ? detail : fallback
            logStderr("launchctl bootstrap failed (exit \(bootstrapRes.status)): \(msg)")
            return 1
        }

        print("Installed and loaded LaunchAgent '\(LaunchAgentConfig.label)'")
        print("  Plist:    \(plistURL.path)")
        print("  Binary:   \(validatedBinary)")
        print("  Listen:   \(normalizedListen)")
        print("  Max tabs: \(maxTabs)")
        print("  Idle TTL: \(idleTTL)")
        print("  Log:      \(logURL.path)")
        return 0

    case "uninstall":
        _ = runLaunchctl(["bootout", serviceTarget])
        let fm = FileManager.default
        if fm.fileExists(atPath: plistURL.path) {
            do {
                try fm.removeItem(at: plistURL)
            } catch {
                logStderr("Failed to remove LaunchAgent plist '\(plistURL.path)': \(error.localizedDescription)")
                return 1
            }
            print("Uninstalled LaunchAgent '\(LaunchAgentConfig.label)' and removed \(plistURL.path)")
        } else {
            print("LaunchAgent '\(LaunchAgentConfig.label)' is not installed (no plist at \(plistURL.path))")
        }
        return 0

    case "status":
        let daemonURL = flagValue("--url", in: actionArgs) ?? defaultDaemonURL
        let base = daemonURL.hasSuffix("/") ? String(daemonURL.dropLast()) : daemonURL
        let plistExists = FileManager.default.fileExists(atPath: plistURL.path)
        let printRes = runLaunchctl(["print", serviceTarget])
        let loaded = printRes.status == 0

        var pidLine: String?
        var stateLine: String?
        if loaded {
            for rawLine in printRes.stdout.components(separatedBy: "\n") {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if pidLine == nil, trimmed.hasPrefix("pid = ") {
                    pidLine = String(trimmed.dropFirst("pid = ".count))
                } else if stateLine == nil, trimmed.hasPrefix("state = ") {
                    stateLine = String(trimmed.dropFirst("state = ".count))
                }
            }
        }

        let healthStatus: String
        switch sendHTTPRequest(urlString: "\(base)/health", method: "GET", timeoutSeconds: 1.5) {
        case .success((let code, let data)) where code == 200:
            let body = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            healthStatus = "ok (\(base)/health -> \(body))"
        case .success((let code, _)):
            healthStatus = "HTTP \(code) (\(base)/health)"
        case .failure:
            healthStatus = "unreachable (\(base)/health)"
        }

        print("Label:       \(LaunchAgentConfig.label)")
        print("Plist:       \(plistExists ? "installed" : "missing") (\(plistURL.path))")
        if loaded {
            var details: [String] = []
            if let stateLine { details.append("state=\(stateLine)") }
            if let pidLine { details.append("pid=\(pidLine)") }
            let suffix = details.isEmpty ? "" : " (\(details.joined(separator: ", ")))"
            print("LaunchAgent: loaded\(suffix)")
        } else {
            print("LaunchAgent: not loaded")
        }
        print("Health:      \(healthStatus)")
        return 0

    default:
        logStderr("Unknown service subcommand '\(action)'. Expected: install, uninstall, or status.")
        return 2
    }
}

// MARK: - LaunchServices start

/// What the installed service reports on `/v1/features`: its own update mode, which can differ
/// from this process's because environment variables apply per process. Nil for a service that
/// predates the route or is not running.
private func installedServiceFeatures() -> DaemonFeatures? {
    guard let base = installedServiceBaseURL(),
          case .success((200, let data)) = sendHTTPRequest(urlString: "\(base)/v1/features", method: "GET", timeoutSeconds: 1.5)
    else {
        return nil
    }
    return try? JSONDecoder().decode(DaemonFeatures.self, from: data)
}

private func installedServiceBaseURL() -> String? {
    var listen = "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"
    if let plist = NSDictionary(contentsOf: LaunchAgentConfig.defaultPlistURL()),
       let arguments = plist["ProgramArguments"] as? [String],
       let index = arguments.firstIndex(of: "--listen"), index + 1 < arguments.count
    {
        listen = arguments[index + 1]
    }
    guard let parsed = parseListenAddress(listen) else { return nil }
    let host = (parsed.host == "0.0.0.0" || parsed.host == "::") ? "127.0.0.1" : parsed.host
    let hostPart = host.contains(":") ? "[\(host)]" : host
    return "http://\(hostPart):\(parsed.port)"
}

/// The version the installed service reports on `/health`, read from the LaunchAgent's `--listen`.
private func installedServiceHealthVersion() -> String? {
    var listen = "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"
    if let plist = NSDictionary(contentsOf: LaunchAgentConfig.defaultPlistURL()),
       let arguments = plist["ProgramArguments"] as? [String],
       let index = arguments.firstIndex(of: "--listen"), index + 1 < arguments.count
    {
        listen = arguments[index + 1]
    }
    guard let parsed = parseListenAddress(listen) else { return nil }
    let host = (parsed.host == "0.0.0.0" || parsed.host == "::") ? "127.0.0.1" : parsed.host
    let hostPart = host.contains(":") ? "[\(host)]" : host
    guard case .success((200, let data)) = sendHTTPRequest(
        urlString: "http://\(hostPart):\(parsed.port)/health", method: "GET", timeoutSeconds: 1.5
    ) else {
        return nil
    }
    return (try? JSONDecoder().decode([String: String].self, from: data))?["version"]
}

/// Whether this executable is the one the LaunchAgent runs (its first `ProgramArguments` entry).
private func isInstalledServiceBinary() -> Bool {
    guard let plist = NSDictionary(contentsOf: LaunchAgentConfig.defaultPlistURL()),
          let binary = (plist["ProgramArguments"] as? [String])?.first
    else {
        return false
    }
    let mine = resolveCurrentExecutableURL().resolvingSymlinksInPath().standardizedFileURL.path
    return URL(fileURLWithPath: binary).resolvingSymlinksInPath().standardizedFileURL.path == mine
}

/// Sparkle can open a new process or send a reopen event to the restarted service.
/// Only the installed bundle consumes the marker, and only for the installed update's version.
private func consumeUpdateRelaunch() -> Bool {
    let preferences = UserDefaults.standard
    guard preferences.string(forKey: pendingDesktopRelaunchVersionKey) == appVersion else { return false }
    preferences.removeObject(forKey: pendingDesktopRelaunchVersionKey)
    return true
}

/// A LaunchServices start has no terminal, so write where a person can find it: the service log
/// (`~/Library/Logs/vapor-browser.log`) and the unified log (Console.app).
private func reportLaunchServicesProblem(_ message: String) {
    NSLog("vapor-browser: %@", message)
    logStderr(message)
    let logURL = LaunchAgentConfig.defaultLogURL()
    let line = Data("[vapor-browser] \(ISO8601DateFormatter().string(from: Date())) \(message)\n".utf8)
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    } else {
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? line.write(to: logURL)
    }
}

private func versionAfterUpdate(_ target: String) -> String? {
    // After an update, KeepAlive may have respawned the old daemon, which can take several
    // seconds to listen. Wait for it (up to ~15 s) while the service is loaded, so a slow
    // start is not mistaken for "not running" and the old code left in place.
    var runningVersion = installedServiceHealthVersion()
    if runningVersion == nil, runLaunchctl(["print", target]).status == 0 {
        let deadline = Date().addingTimeInterval(15)
        while runningVersion == nil, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            runningVersion = installedServiceHealthVersion()
        }
    }
    return runningVersion
}

private func restoreInstalledService(_ target: String, runningVersion: String?) {
    let arguments = NoArgumentLaunch.kickstartArguments(
        serviceTarget: target, runningVersion: runningVersion, thisVersion: appVersion,
        isServiceBinary: isInstalledServiceBinary()
    )
    let result = runLaunchctl(arguments)
    if result.status != 0 {
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        reportLaunchServicesProblem(
            "Could not start the Vapor Browser service (launchctl \(arguments.joined(separator: " ")) exited \(result.status): \(detail)). Run `vapor-browser service install`."
        )
    } else if arguments.contains("-k") {
        reportLaunchServicesProblem(
            "Restarted the Vapor Browser service: it was running \(runningVersion ?? "?"), this bundle is \(appVersion)."
        )
    }
}

// MARK: - Main Entry Point

let rawArgs = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }

if rawArgs.isEmpty {
    // Finder, `open` and Sparkle's relaunch start the app through LaunchServices with no
    // arguments. Only a matching updater relaunch should stay in the background.
    let action = NoArgumentLaunch.decide(
        arguments: rawArgs,
        runningFromAppBundle: Bundle.main.bundleURL.pathExtension == "app",
        stdinIsTerminal: isatty(STDIN_FILENO) != 0,
        stdoutIsTerminal: isatty(STDOUT_FILENO) != 0,
        launchAgentInstalled: isInstalledServiceBinary()
    )
    switch action {
    case .kickstartService:
        let target = "gui/\(getuid())/\(LaunchAgentConfig.label)"
        NoArgumentLaunch.launchInstalled(
            updateRelaunch: consumeUpdateRelaunch(),
            versionAfterUpdate: { versionAfterUpdate(target) },
            restoreService: { restoreInstalledService(target, runningVersion: $0) },
            showDesktop: runDesktopBrowser
        )
    case .printHelp:
        printHelp()
    case .openDesktop:
        runDesktopBrowser()
    }
    exit(0)
}

if hasFlag(["-h", "--help"], in: [rawArgs[0]]) {
    printHelp()
    exit(0)
}

if hasFlag(["-v", "--version"], in: [rawArgs[0]]) {
    print("vapor-browser \(appVersion)")
    exit(0)
}

let subcommand = rawArgs[0]
let subArgs = Array(rawArgs.dropFirst())
let commandStarted = Date()

// `vapor-browser <command> --help` prints that command's usage and runs nothing.
if CommandHelp.wantsHelp(subArgs, command: subcommand) {
    if let section = CommandHelp.section(for: subcommand, in: helpText()) {
        print("USAGE:\n\(section)\n\nRun `vapor-browser --help` for every command and the global options.")
    } else {
        printHelp()
    }
    exit(0)
}

// This process has no agent interface. It receives no profile, account,
// navigation URL, or payment data, and returns no page contents.
if subcommand == "checkout" {
    guard subArgs == ["openrouter"] else {
        logStderr("Usage: vapor-browser checkout openrouter")
        exit(2)
    }
    let markers = ["VAPOR_SESSION_ID", "VAPOR_TASK_ID", "VAPOR_ACCOUNT_ID", "VAPOR_OPENCODE_CHILD",
                   "VAPOR_SESSION_TOKEN", "VAPOR_SESSION_CREDENTIAL", "VAPOR_SESSION_LINK_CREDENTIAL"]
    guard isatty(STDIN_FILENO) != 0, !markers.contains(where: { getenv($0) != nil }) else {
        logStderr("Open checkout from a personal terminal.")
        exit(2)
    }
    _ = NSApplication.shared
    installStandardMenus(quitTitle: "Close private checkout")
    exit(CreditWindow.run())
}

/// Records the command (name only) and exits. The daemon (`serve`) and maintainer commands report nothing.
func finishCommand(_ code: Int32) -> Never {
    if subcommand != "serve", subcommand != "render-marketing" {
        AppTelemetry.recordCommand(subcommand, arguments: subArgs, exitCode: code, started: commandStarted)
    }
    exit(code)
}

// `mcp` speaks JSON-RPC on stdio and `serve` is started by launchd: neither is a person at a
// terminal. `telemetry` shows its own state.
if !["serve", "mcp", "telemetry", "render-marketing"].contains(subcommand) {
    AppTelemetry.showCLINoticeIfNeeded()
}

switch subcommand {
case "serve":
    // Sparkle uses Bundle.main. A manual service started through the CLI link
    // must run the app's own executable, with the same PID and arguments.
    let invoked = resolveCurrentExecutableURL()
    if Bundle.main.bundleURL.pathExtension != "app",
       let executable = browserBundle(for: invoked)?.executableURL,
       invoked.path != executable.path {
        executable.path.withCString { path in
            var arguments = Array(UnsafeBufferPointer(start: CommandLine.unsafeArgv, count: Int(CommandLine.argc) + 1))
            arguments[0] = UnsafeMutablePointer(mutating: path)
            _ = execv(path, &arguments)
        }
        logStderr("Couldn’t start the service from VaporBrowser.app.")
        exit(1)
    }
    exit(runServe(args: subArgs))

case "service":
    finishCommand(runService(args: subArgs))

case "login":
    finishCommand(runLogin(args: subArgs))

case "mcp":
    if hasFlag(["--standalone"], in: subArgs) {
        McpStdio.runStandalone()
        finishCommand(0)
    } else {
        let daemonURL = flagValue("--url", in: subArgs) ?? defaultDaemonURL
        McpStdio.runDaemonProxy(daemonURL: daemonURL)
        finishCommand(0)
    }

case "mcp-config":
    finishCommand(runMcpConfig(args: subArgs))

case "skill":
    print(VaporSkillDocument.markdown)
    finishCommand(0)

case "setup-agents":
    finishCommand(runSetupAgents(args: subArgs))

case "telemetry":
    finishCommand(runTelemetry(args: subArgs))

case "render-marketing":
    // Maintainer command: writes README and website screenshots from the real handoff UI.
    guard let outputDir = subArgs.first(where: { !$0.hasPrefix("-") }) else {
        logStderr("Usage: vapor-browser render-marketing <output-dir>")
        exit(2)
    }
    do {
        for path in try MarketingRenderer.renderAll(to: outputDir) {
            print(path)
        }
        exit(0)
    } catch {
        logStderr("render-marketing failed: \(error)")
        exit(1)
    }

case "check-updates":
    let app = browserBundle(for: resolveCurrentExecutableURL()) ?? Bundle.main
    let feedURL = app.object(forInfoDictionaryKey: "SUFeedURL") as? String
    print("vapor-browser v\(appVersion) (build \(VaporBrowserVersion.buildNumber))")
    if let feedURL { print("Appcast feed: \(feedURL)") }
    let (checkMode, checkModeReason) = currentUpdateMode(bundle: app)
    if BundlePlacement.isEmbeddedInAnotherApp(bundlePath: app.bundleURL.path) {
        print("Automatic updates: handled by the app this copy is bundled in; Sparkle is disabled here.")
    } else if app.bundleURL.pathExtension != "app" || app.bundleIdentifier == nil {
        print("Install VaporBrowser.app for automatic updates.")
    } else if checkMode == .notify {
        print("Automatic updates: notify only. Vapor Browser checks for releases without installing them.")
    } else if checkMode == .off {
        print("Automatic updates: off (\(checkModeReason ?? "disabled")).")
    } else {
        print("Automatic updates: enabled via Sparkle 2. The app and login service install updates when idle. A manual service installs on exit.")
    }
    // The service decides for itself: its environment, not this shell's, applies to it.
    if let features = installedServiceFeatures() {
        // spec[impl update.daemon.pending-shown]
        print("Running service: v\(features.version)")
        print("Service updates: \(features.updates.mode)\(features.updates.reason.map { " (\($0))" } ?? "")")
        if let pending = features.updatePending {
            print("Service update waiting to install: v\(pending.version)")
        } else if features.version != appVersion {
            print("The service reports no pending update. The CLI can come from a separate installation.")
        }
    } else if let running = installedServiceHealthVersion() {
        print("Running service: v\(running) (update status unavailable)")
    }
    print("Environment variables apply only to the process that has them. To turn updates off for the service, set [update] mode = \"off\" in ~/.config/vapor/config.toml.")
    finishCommand(0)

case "help":
    printHelp()
    finishCommand(0)

case "version":
    print("vapor-browser \(appVersion)")
    finishCommand(0)

default:
    finishCommand(runDaemonCommandCLI(command: subcommand, args: subArgs))
}
