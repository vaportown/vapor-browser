import Foundation

// MARK: - Whether the daemon's Sparkle updater runs

public enum UpdateMode: String, Equatable, Sendable {
    /// Check, download, and install when idle.
    case auto
    /// Check and report, never download or install.
    case notify
    /// No checks.
    case off
}

public enum UpdateSettings {
    /// `~/.config/vapor/config.toml`, shared with the `vapor` CLI (`XDG_CONFIG_HOME` honoured).
    public static func configFileURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        TelemetryConsentStore.defaultFileURL(env: env).deletingLastPathComponent().appendingPathComponent("config.toml")
    }

    /// `mode` from the `[update]` table of a TOML document, or nil when absent or not one of
    /// `auto`, `notify`, and `off`. Only that key is read.
    public static func configuredMode(toml: String) -> UpdateMode? {
        var inUpdateTable = false
        for rawLine in toml.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if let hash = line.firstIndex(of: "#") { line = String(line[..<hash]).trimmingCharacters(in: .whitespaces) }
            guard !line.isEmpty else { continue }
            if line.hasPrefix("[") {
                inUpdateTable = line == "[update]"
                continue
            }
            guard inUpdateTable, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard key == "mode" else { continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return UpdateMode(rawValue: value)
        }
        return nil
    }

    /// The effective mode for the daemon's updater, and why when it is not `auto`.
    ///
    /// `VAPOR_DISABLE_UPDATES=1` turns updates off. `VAPOR_DISABLE_AUTOUPDATE=1` and `CI` turn off
    /// background checks, which are the only checks the daemon makes. A copy bundled in another
    /// app never updates itself.
    public static func mode(env: [String: String], configTOML: String?, embeddedInAnotherApp: Bool) -> (UpdateMode, String?) {
        if embeddedInAnotherApp { return (.off, "bundled inside another app, which updates it") }
        if TelemetryPolicy.isTruthy(env["VAPOR_DISABLE_UPDATES"]) { return (.off, "VAPOR_DISABLE_UPDATES is set") }
        if TelemetryPolicy.isTruthy(env["VAPOR_DISABLE_AUTOUPDATE"]) { return (.off, "VAPOR_DISABLE_AUTOUPDATE is set") }
        if env["CI"] != nil { return (.off, "CI is set") }
        switch configTOML.flatMap(configuredMode(toml:)) {
        case .off: return (.off, "[update] mode = \"off\" in ~/.config/vapor/config.toml")
        case .notify: return (.notify, "[update] mode = \"notify\" in ~/.config/vapor/config.toml")
        case .auto, nil: return (.auto, nil)
        }
    }
}

// MARK: - Restarting the service into a version installed on disk

/// A running service keeps the code it started with. When a newer copy is installed in its place
/// (Sparkle, `scripts/install.sh`, or the app it is bundled in), the daemon exits once idle and
/// `launchd` (`KeepAlive`) starts the installed copy. It never exits mid-command.
public enum ServiceRestartPolicy {
    public enum Decision: Equatable, Sendable {
        case none
        /// A different version is installed but restarting now would interrupt someone.
        case waitForIdle(installedVersion: String)
        case restart(installedVersion: String)
    }

    /// Default: the installed copy is checked once a minute.
    public static let checkInterval: TimeInterval = 60

    /// - Parameters:
    ///   - runningVersion: the version this process runs.
    ///   - installedVersion: the version in the bundle on disk now, nil if unreadable.
    ///   - installedVersionAtStart: the version on disk when this process started. A bundle whose
    ///     Info.plist never matched the running code (a development copy) must not restart in a loop,
    ///     so only a change since start counts.
    ///   - managedByLaunchd: this process is the LaunchAgent's job, so `launchd` restarts it.
    ///   - hasVisibleDesktopWindow: a person has the desktop browser open.
    ///   - inFlightRequests: HTTP requests being handled now.
    ///   - tabs: every open tab.
    public static func decide(
        runningVersion: String,
        installedVersion: String?,
        installedVersionAtStart: String?,
        managedByLaunchd: Bool,
        hasVisibleDesktopWindow: Bool,
        inFlightRequests: Int,
        tabs: [TabActivitySnapshot],
        nowMs: UInt64,
        quietMs: UInt64 = UpdateInstallGate.defaultQuietMs
    ) -> Decision {
        guard managedByLaunchd, let installedVersion, !installedVersion.isEmpty, installedVersion != runningVersion,
              installedVersion != installedVersionAtStart
        else {
            return .none
        }
        let idle = !hasVisibleDesktopWindow && inFlightRequests == 0
            && UpdateInstallGate.canInstallNow(tabs: tabs, nowMs: nowMs, quietMs: quietMs)
        return idle ? .restart(installedVersion: installedVersion) : .waitForIdle(installedVersion: installedVersion)
    }

    /// The launchd job runs with `XPC_SERVICE_NAME` set to its label. A daemon a CLI command
    /// started is not restarted by launchd, so it must never exit for an update.
    public static func isLaunchdJob(env: [String: String], label: String = LaunchAgentConfig.label) -> Bool {
        env["XPC_SERVICE_NAME"] == label
    }
}

// MARK: - Version handshake (`GET /v1/features`)

/// What `GET /v1/features` reports, in the shape `vapord` uses, so Vapor.app can show version skew.
public struct DaemonFeatures: Codable, Equatable, Sendable {
    public struct ProtocolRange: Codable, Equatable, Sendable {
        public var min: Int
        public var max: Int
    }

    public struct PendingUpdate: Codable, Equatable, Sendable {
        public var version: String
    }

    public static let protocolRange = ProtocolRange(min: 1, max: 1)
    public static let names = ["health", "rpc", "mcp", "profiles", "handoff", "history", "workflows", "idle-restart", "telemetry"]

    public var version: String
    public var daemonProtocol: ProtocolRange
    public var features: [String]
    public var updatePending: PendingUpdate?
    /// Open tabs. `vapord` counts harness sessions here; for the browser a tab is the unit an
    /// update restart would close.
    public var liveSessions: Int

    public init(version: String, updatePending: String?, liveSessions: Int) {
        self.version = version
        self.daemonProtocol = Self.protocolRange
        self.features = Self.names
        self.updatePending = updatePending.map(PendingUpdate.init(version:))
        self.liveSessions = liveSessions
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(daemonProtocol, forKey: .daemonProtocol)
        try container.encode(features, forKey: .features)
        // Always present, `null` when nothing is pending.
        try container.encode(updatePending, forKey: .updatePending)
        try container.encode(liveSessions, forKey: .liveSessions)
    }
}
