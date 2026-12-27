// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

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
        case .notify: return (.notify, "[update] mode = \"notify\" in ~/.config/vapor/config.toml: checks and reports, never installs")
        case .auto, nil: return (.auto, nil)
        }
    }
}

// MARK: - Restarting the service into a version installed on disk

/// Tracks how long the service has been idle: no open tab, no open request, and no desktop
/// window. An update restart (Sparkle's or a newer copy on disk) waits for this to last
/// `ServiceRestartPolicy.minimumIdleMs`, so it never closes a tab or interrupts a command.
public struct ServiceIdleTracker: Equatable, Sendable {
    public private(set) var idleSinceMs: UInt64?

    public init() {}

    public static func isIdle(openTabs: Int, inFlightRequests: Int, hasVisibleDesktopWindow: Bool,
                              hasTemporaryAgentConnection: Bool = false) -> Bool {
        // A Finder connection lasts only for this launch. A restart would revoke access.
        openTabs == 0 && inFlightRequests == 0 && !hasVisibleDesktopWindow && !hasTemporaryAgentConnection
    }

    public mutating func observe(idle: Bool, nowMs: UInt64) {
        if !idle {
            idleSinceMs = nil
        } else if idleSinceMs == nil {
            idleSinceMs = nowMs
        }
    }

    public func idleForMs(nowMs: UInt64) -> UInt64 {
        guard let idleSinceMs, nowMs >= idleSinceMs else { return 0 }
        return nowMs - idleSinceMs
    }
}

/// A running service keeps the code it started with. When a newer copy is installed in its place
/// (`scripts/install.sh`, or the app it is bundled in), the daemon exits once it has had no open
/// tab and no request for a minute, and `launchd` (`KeepAlive`) starts the installed copy.
public enum ServiceRestartPolicy {
    /// LaunchServices can reopen the app, and launchd can restore its own job.
    /// Neither can replay the caller's listener settings for a manual service.
    public static func canRelaunch(desktop: Bool, managedByLaunchd: Bool) -> Bool {
        desktop || managedByLaunchd
    }

    public enum Decision: Equatable, Sendable {
        case none
        /// A different version is installed but a tab is open or something is in flight.
        case waitForIdle(installedVersion: String)
        case restart(installedVersion: String)
    }

    /// How often idleness and the installed copy are checked.
    public static let checkInterval: TimeInterval = 15
    /// Zero open tabs (`liveSessions == 0`) and no request for this long before a restart.
    public static let minimumIdleMs: UInt64 = 60_000

    /// - Parameters:
    ///   - runningVersion: the version this process runs.
    ///   - installedVersion: the version in the bundle on disk now, nil if unreadable.
    ///   - installedVersionAtStart: the version on disk when this process started. A bundle whose
    ///     Info.plist never matched the running code (a development copy) must not restart in a loop,
    ///     so only a change since start counts.
    ///   - managedByLaunchd: this process is the LaunchAgent's job, so `launchd` restarts it.
    ///   - idleForMs: how long `ServiceIdleTracker` has seen no tab, request, or window.
    public static func decide(
        runningVersion: String,
        installedVersion: String?,
        installedVersionAtStart: String?,
        managedByLaunchd: Bool,
        idleForMs: UInt64
    ) -> Decision {
        guard managedByLaunchd, let installedVersion, !installedVersion.isEmpty, installedVersion != runningVersion,
              installedVersion != installedVersionAtStart
        else {
            return .none
        }
        return idleForMs >= minimumIdleMs ? .restart(installedVersion: installedVersion) : .waitForIdle(installedVersion: installedVersion)
    }

    /// The launchd job runs with `XPC_SERVICE_NAME` set to its label. A daemon a CLI command
    /// started is not restarted by launchd, so it must never exit for an update.
    public static func isLaunchdJob(env: [String: String], label: String = LaunchAgentConfig.label) -> Bool {
        env["XPC_SERVICE_NAME"] == label
    }
}

// MARK: - Version handshake (`GET /v1/features`)

/// What vapor-browser's `GET /v1/features` reports, so Vapor.app can show version skew and the
/// service's own update settings (environment variables apply per process, so a client cannot
/// infer them from its own environment).
public struct DaemonFeatures: Codable, Equatable, Sendable {
    public struct ProtocolRange: Codable, Equatable, Sendable {
        public var min: Int
        public var max: Int
    }

    public struct PendingUpdate: Codable, Equatable, Sendable {
        public var version: String
    }

    public struct Updates: Codable, Equatable, Sendable {
        public var mode: String
        public var reason: String?

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(mode, forKey: .mode)
            try container.encode(reason, forKey: .reason)
        }
    }

    public static let protocolRange = ProtocolRange(min: 1, max: 1)
    public static let names = ["health", "rpc", "mcp", "profiles", "handoff", "history", "workflows", "idle-restart", "telemetry"]

    public var version: String
    public var daemonProtocol: ProtocolRange
    public var features: [String]
    public var updatePending: PendingUpdate?
    /// Open tabs. An update restarts the service only after this has been 0 for a minute.
    public var liveSessions: Int
    public var updates: Updates

    public init(version: String, updatePending: String?, liveSessions: Int,
                updateMode: UpdateMode = .auto, updateModeReason: String? = nil) {
        self.version = version
        self.daemonProtocol = Self.protocolRange
        self.features = Self.names
        self.updatePending = updatePending.map(PendingUpdate.init(version:))
        self.liveSessions = liveSessions
        self.updates = Updates(mode: updateMode.rawValue, reason: updateModeReason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(daemonProtocol, forKey: .daemonProtocol)
        try container.encode(features, forKey: .features)
        // Always present, `null` when nothing is pending.
        try container.encode(updatePending, forKey: .updatePending)
        try container.encode(liveSessions, forKey: .liveSessions)
        try container.encode(updates, forKey: .updates)
    }
}
