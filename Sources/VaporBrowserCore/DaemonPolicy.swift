// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

// MARK: - Page-initiated navigation

/// Which URLs web content may send a tab's main frame to.
///
/// A page that can move its own tab to `file:` or `data:` turns the agent's `eval` and `snapshot`
/// into a way to read local files, so pages may only navigate a tab (links, `location`,
/// `window.open`, `target="_blank"`) to `http:` and `https:` URLs, plus the inert `about:blank`.
/// URLs the agent asks for with `open` or `navigate` are not subject to this policy.
public enum WebNavigationPolicy {
    public static func allowsPageInitiatedNavigation(to url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "http", "https":
            return true
        case "about":
            return url.absoluteString.lowercased() == "about:blank"
        default:
            return false
        }
    }

    /// Whether WebKit's navigation to `seen` is the load the agent asked for (`requested`).
    /// WebKit rewrites URLs before asking: `file:/x` becomes `file:///x`, scheme and host case are
    /// lowered, percent escapes may change case. Compare the normalized forms so the agent's own
    /// `file:` or `data:` load is not mistaken for a page navigation.
    public static func isSameNavigationTarget(requested: URL, seen: URL) -> Bool {
        normalizedTarget(requested) == normalizedTarget(seen)
    }

    static func normalizedTarget(_ url: URL) -> String {
        let raw = url.absoluteString
        guard let colon = raw.firstIndex(of: ":") else { return uppercasePercentEscapes(raw) }
        let scheme = raw[..<colon].lowercased()
        var rest = String(raw[raw.index(after: colon)...])
        if scheme == "file" {
            // file:/x, file:///x and file://localhost/x name the same file.
            if rest.lowercased().hasPrefix("//localhost/") {
                rest = String(rest.dropFirst("//localhost".count))
            } else if rest.hasPrefix("///") {
                rest = String(rest.dropFirst(2))
            }
            return "file://" + uppercasePercentEscapes(rest)
        }
        if rest.hasPrefix("//") {
            // Lowercase the authority (host); leave userinfo/path untouched apart from escapes.
            let afterSlashes = rest.dropFirst(2)
            let end = afterSlashes.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterSlashes.endIndex
            rest = "//" + afterSlashes[..<end].lowercased() + afterSlashes[end...]
        }
        return scheme + ":" + uppercasePercentEscapes(rest)
    }

    private static func uppercasePercentEscapes(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        var chars = Array(value)[...]
        while let ch = chars.first {
            chars = chars.dropFirst()
            if ch == "%", chars.count >= 2, chars[chars.startIndex].isHexDigit, chars[chars.startIndex + 1].isHexDigit {
                out.append("%")
                out.append(contentsOf: String(chars.prefix(2)).uppercased())
                chars = chars.dropFirst(2)
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// Popups (`window.open`, `target="_blank"`) are loaded into the opener's tab. Only http(s).
    public static func allowsPopup(to url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}

// MARK: - Where the running bundle lives

public enum BundlePlacement {
    /// True when `bundlePath` (a `.app`) sits inside another app's bundle, such as
    /// `Vapor.app/Contents/Helpers/VaporBrowser.app`. The parent app owns updates there: a
    /// self-update would replace signed files inside the parent and break its code signature.
    public static func isEmbeddedInAnotherApp(bundlePath: String) -> Bool {
        let standardized = URL(fileURLWithPath: bundlePath).standardizedFileURL
        let components = standardized.deletingLastPathComponent().pathComponents
        // Any ancestor `X.app/Contents` means another bundle contains this one.
        for index in components.indices.dropLast() where components[index].lowercased().hasSuffix(".app") {
            if components[index + 1] == "Contents" {
                return true
            }
        }
        return false
    }

    // spec[impl update.apps.own-channel]
    public static func packageManaged(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        return !Set(resolved.pathComponents).isDisjoint(with: ["Cellar", "Caskroom", "NixStore"])
            || resolved.path.hasPrefix("/nix/store/")
    }

    /// Whether the in-app Sparkle updater may run for this bundle.
    public static func allowsSelfUpdate(bundlePath: String, hasBundleIdentifier: Bool) -> Bool {
        guard hasBundleIdentifier, URL(fileURLWithPath: bundlePath).pathExtension.lowercased() == "app" else {
            return false
        }
        return !isEmbeddedInAnotherApp(bundlePath: bundlePath)
            && !packageManaged(URL(fileURLWithPath: bundlePath))
    }
}

// MARK: - Launched with no arguments

public enum NoArgumentLaunch {
    public enum Action: Equatable, Sendable {
        /// A person ran the binary in a terminal: print help.
        case printHelp
        /// LaunchServices opened the bundle without an installed agent service.
        case openDesktop
        /// LaunchServices (Finder, Sparkle relaunch, `open`) started the app: ask launchd to
        /// start the installed service instead of exiting with the service down.
        case kickstartService
    }

    /// LaunchServices passes no arguments (or only a legacy `-psn_` one) and no terminal.
    public static func decide(
        arguments: [String],
        runningFromAppBundle: Bool,
        stdinIsTerminal: Bool,
        stdoutIsTerminal: Bool,
        launchAgentInstalled: Bool
    ) -> Action {
        let meaningful = arguments.filter { !$0.hasPrefix("-psn_") }
        guard meaningful.isEmpty,
              runningFromAppBundle,
              !stdinIsTerminal,
              !stdoutIsTerminal
        else {
            return .printHelp
        }
        return launchAgentInstalled ? .kickstartService : .openDesktop
    }
}

extension NoArgumentLaunch {
    /// An ordinary launch can start a missing service. Leave a version change
    /// to the running service's idle checks, even if the app on disk is newer.
    /// Only Sparkle's silent relaunch needs to check which version KeepAlive
    /// started. Finish that recovery before this process exits.
    package static func launchInstalled(
        updateRelaunch: Bool,
        versionAfterUpdate: () -> String?,
        restoreService: @escaping @Sendable (String?) -> Void,
        showDesktop: () -> Void
    ) {
        if updateRelaunch {
            restoreService(versionAfterUpdate())
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { restoreService(nil) }
        showDesktop()
    }

    /// `launchctl` arguments for the LaunchServices start. Sparkle relaunches the app this way
    /// after installing an update; launchd's KeepAlive may already have restarted the previous
    /// version before the new bundle was in place. When the running daemon reports a different
    /// version than this binary, and this binary is the one the LaunchAgent runs, restart the
    /// service (`-k`) so launchd loads the bundle on disk. A stray copy opened from elsewhere never
    /// restarts the service. Otherwise only start it if it is not running.
    public static func kickstartArguments(
        serviceTarget: String,
        runningVersion: String?,
        thisVersion: String,
        isServiceBinary: Bool = true
    ) -> [String] {
        if isServiceBinary, let runningVersion, runningVersion != thisVersion {
            return ["kickstart", "-k", serviceTarget]
        }
        return ["kickstart", serviceTarget]
    }
}

// MARK: - When a downloaded update may install

public enum UpdateInstallGate {
    /// Default quiet period: no tab used for this long before an update restarts the daemon.
    public static let defaultQuietMs: UInt64 = 5 * 60 * 1000

    /// An update restarts the daemon, closing every tab, so it waits until no window is visible
    /// or minimized, no handoff is open, nothing is in flight, and no tab was used within `quietMs`.
    public static func canInstallNow(tabs: [TabActivitySnapshot], nowMs: UInt64, quietMs: UInt64) -> Bool {
        tabs.allSatisfy { tab in
            !tab.isProtected && nowMs >= tab.lastActiveAtMs && nowMs - tab.lastActiveAtMs >= quietMs
        }
    }
}

// MARK: - Navigation load tracking

/// Tracks the lifecycle of a single engine-driven main-frame load (`open`, `navigate`, `back`, `reload`).
///
/// Prevents WebKit timing and fallback quirks from misreporting a failed load as an `about:blank` success:
/// 1. **Pre-wait settlement:** WebKit can reject a restricted port (such as `:1`) or invalid target
///    synchronously inside `WKWebView.load(_:)` before `waitForLoad` registers its continuation.
///    Keeping `.settled(Result)` until the next `begin()` ensures `waitForLoad` rethrows that error
///    instead of treating `!isLoading` as success.
/// 2. **Unrelated navigation callbacks:** A newly created `WKWebView`'s implicit initial
///    `about:blank` load (`navigation == nil` or another `WKNavigation` identity) must neither mark
///    the requested load as committed nor resolve its waiter. Once the tracked load has committed a
///    real document, a client-side redirect started by that page may adopt the follow-up identity.
/// 3. **Silent `about:blank` fallback:** If WebKit finishes the tracked `WKNavigation` for a
///    non-`about:blank` target while the web view's URL is still empty/`about:blank` (and no explicit
///    `about:blank` redirect was permitted), the load fails closed instead of returning a blank tab.
public struct NavigationLoadTracker: Sendable {
    public enum Phase: Sendable {
        case idle
        case loading
        case settled(Result<Void, Error>)
    }

    public enum FinishDisposition: Equatable, Sendable {
        case ignored
        case succeeded
        case failedBlankFallback
    }

    public private(set) var phase: Phase = .idle
    public private(set) var didCommitSinceLoadBegan = false
    private var boundNavigation = false
    private var activeNavigationID: ObjectIdentifier?
    private var expectsNonBlankTarget = false

    public init() {}

    public var isLoading: Bool {
        if case .loading = phase { return true }
        return false
    }

    public static func isBlankOrEmpty(_ url: URL?) -> Bool {
        guard let raw = url?.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return true
        }
        return raw.lowercased() == "about:blank"
    }

    public mutating func begin(expectsNonBlankTarget: Bool = false) {
        phase = .loading
        didCommitSinceLoadBegan = false
        boundNavigation = false
        activeNavigationID = nil
        self.expectsNonBlankTarget = expectsNonBlankTarget
    }

    /// Marks that `decidePolicyFor` explicitly allowed a main-frame navigation to `about:blank`
    /// initiated after the requested page already committed (e.g. a script setting `location.href`).
    /// Ignored before commit so initial WebKit `about:blank` setup cannot disarm `expectsNonBlankTarget`.
    public mutating func allowBlankNavigation() {
        guard didCommitSinceLoadBegan else { return }
        expectsNonBlankTarget = false
    }

    /// Binds the `WKNavigation` returned by `WKWebView.load` / `goBack` / `reload`.
    /// Returns an immediate terminal result if `navigationID == nil` and the load is still `.loading`.
    @discardableResult
    public mutating func bind(
        navigationID: ObjectIdentifier?,
        missingNavigationError: Error?
    ) -> Result<Void, Error>? {
        guard case .loading = phase else { return nil }
        boundNavigation = true
        if let navigationID {
            if !didCommitSinceLoadBegan {
                activeNavigationID = navigationID
            }
            return nil
        }
        let result: Result<Void, Error> = if let missingNavigationError {
            .failure(missingNavigationError)
        } else {
            .success(())
        }
        phase = .settled(result)
        return result
    }

    /// Returns `true` when `navigationID` becomes the newly tracked navigation.
    @discardableResult
    public mutating func didStartProvisionalNavigation(navigationID: ObjectIdentifier?) -> Bool {
        guard case .loading = phase, let navigationID else { return false }
        if !boundNavigation && activeNavigationID == nil {
            activeNavigationID = navigationID
            return true
        }
        if didCommitSinceLoadBegan {
            activeNavigationID = navigationID
            return true
        }
        return false
    }

    /// Returns `true` when this commit belongs to the tracked load and committed an expected document.
    @discardableResult
    public mutating func didCommit(navigationID: ObjectIdentifier?, currentURL: URL?) -> Bool {
        guard case .loading = phase, matchesTracked(navigationID) else { return false }
        if expectsNonBlankTarget && Self.isBlankOrEmpty(currentURL) {
            return false
        }
        didCommitSinceLoadBegan = true
        return true
    }

    /// Evaluates `didFinish` for `navigationID` against the tracked load and `currentURL`.
    public mutating func didFinish(
        navigationID: ObjectIdentifier?,
        currentURL: URL?,
        blankFallbackError: @autoclosure () -> Error
    ) -> FinishDisposition {
        guard case .loading = phase, matchesTracked(navigationID) else { return .ignored }
        if expectsNonBlankTarget && Self.isBlankOrEmpty(currentURL) {
            phase = .settled(.failure(blankFallbackError()))
            return .failedBlankFallback
        }
        phase = .settled(.success(()))
        return .succeeded
    }

    /// Returns `true` when this error settles the tracked load with `.failure(error)`.
    @discardableResult
    public mutating func didFail(
        navigationID: ObjectIdentifier?,
        isCancelled: Bool,
        error: Error
    ) -> Bool {
        guard case .loading = phase else { return false }
        if isCancelled {
            // Ignore cancellation of prior loads during `load(_:)` and post-commit client redirects,
            // but fail immediately if the bound provisional load itself is cancelled before commit.
            guard boundNavigation, !didCommitSinceLoadBegan, matchesTracked(navigationID) else {
                return false
            }
            phase = .settled(.failure(error))
            return true
        }
        if !boundNavigation && activeNavigationID == nil {
            phase = .settled(.failure(error))
            return true
        }
        guard matchesTracked(navigationID) else { return false }
        phase = .settled(.failure(error))
        return true
    }

    /// Settles unconditionally (timeout, tab close, or WebContent crash), preserving `didCommitSinceLoadBegan`.
    public mutating func forceSettle(_ result: Result<Void, Error>) {
        phase = .settled(result)
    }

    private func matchesTracked(_ navigationID: ObjectIdentifier?) -> Bool {
        guard let navigationID, let activeNavigationID else { return false }
        return navigationID == activeNavigationID
    }
}
