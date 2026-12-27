// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

// MARK: - Event envelope (PostHog batch format, posted to vapor.town/t/batch)

public struct TelemetryEvent: Codable, Equatable, Sendable {
    public var event: String
    public var distinctId: String
    public var uuid: String
    public var timestamp: String
    public var properties: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case event
        case distinctId = "distinct_id"
        case uuid
        case timestamp
        case properties
    }

    public init(event: String, distinctId: String, uuid: String = UUID().uuidString.lowercased(),
                timestamp: String, properties: [String: JSONValue]) {
        self.event = event
        self.distinctId = distinctId
        self.uuid = uuid
        self.timestamp = timestamp
        self.properties = properties
    }
}

// MARK: - Enumerated values

/// The only command names `command_run` reports. Anything else, such as a typo, is `other`:
/// a mistyped command can contain text a person did not mean to send.
public enum TelemetryCommand {
    public static let names: Set<String> = [
        "serve", "service", "login", "mcp", "mcp-config", "skill", "setup-agents", "check-updates",
        "telemetry", "help", "version", "health", "profiles", "tabs", "history", "handoff", "open",
        "navigate", "snapshot", "click", "type", "press", "wait", "back", "reload", "logs", "eval",
        "screenshot", "teach", "capabilities", "run", "close", "show", "other",
    ]

    public static func name(for subcommand: String) -> String {
        names.contains(subcommand) ? subcommand : "other"
    }
}

public enum TelemetryFeature: String, CaseIterable, Sendable {
    case loginHandoff = "login_handoff"
    case handoffStarted = "handoff_started"
    case handoffDone = "handoff_done"
    case handoffCancelled = "handoff_cancelled"
    case screenshot
    case snapshot
    case teachWorkflow = "teach_workflow"
    case runWorkflow = "run_workflow"
    case historySearch = "history_search"
    case mcpBridge = "mcp_bridge"
    case desktopBrowser = "desktop_browser"

    // spec[impl telemetry.event.enumerated]
    public static func handoff(_ status: HistoryHandoffStatus) -> Self? {
        switch status {
        case .needsYou: .handoffStarted
        case .done: .handoffDone
        case .cancelled: .handoffCancelled
        case .interrupted: nil
        }
    }

    /// The feature a CLI invocation uses, from the subcommand and flag names only (never values).
    public static func forCommand(_ subcommand: String, arguments: [String]) -> TelemetryFeature? {
        switch subcommand {
        case "login": return .loginHandoff
        case "show": return arguments.contains("--hide") ? nil : .loginHandoff
        case "handoff": return arguments.first == "request" ? .loginHandoff : nil
        case "screenshot": return .screenshot
        case "snapshot": return .snapshot
        case "teach": return .teachWorkflow
        case "run": return .runWorkflow
        case "history": return arguments.first == "search" ? .historySearch : nil
        case "mcp": return .mcpBridge
        default: return nil
        }
    }
}

public enum TelemetryExitClass: String, CaseIterable, Sendable {
    case ok
    case userError = "user_error"
    case error
    case panic

    /// The CLI's exit codes: 0 success, 2 usage errors, anything else a failure.
    public static func from(exitCode: Int32) -> TelemetryExitClass {
        switch exitCode {
        case 0: return .ok
        case 2: return .userError
        default: return .error
        }
    }
}

public enum TelemetryDurationBucket {
    public static let values: Set<String> = ["<1s", "1-10s", "10-60s", ">60s"]

    public static func bucket(seconds: TimeInterval) -> String {
        switch seconds {
        case ..<1: return "<1s"
        case ..<10: return "1-10s"
        case ..<60: return "10-60s"
        default: return ">60s"
        }
    }
}

public enum TelemetryUpdateResult: String, CaseIterable, Sendable {
    case current
    case available
    case blocked
    case error
}

public enum TelemetryInstallMethod: String, CaseIterable, Sendable {
    case script, brew, npm, pip, dmg, sparkle, appstore, testflight, source, unknown

    /// How this copy was installed, from where its bundle lives. Paths are inspected, never sent.
    public static func detect(bundlePath: String, isAppBundle: Bool, isOfficialBuild: Bool) -> TelemetryInstallMethod {
        let path = bundlePath.lowercased()
        if path.contains("/cellar/") || path.contains("/homebrew/") || path.contains("/caskroom/") { return .brew }
        if !isOfficialBuild { return .source }
        // The release ZIP is installed by scripts/install.sh, or dragged into place and then kept
        // current by Sparkle. A copy inside another app arrived with that app.
        if isAppBundle { return BundlePlacement.isEmbeddedInAnotherApp(bundlePath: bundlePath) ? .dmg : .script }
        return .unknown
    }
}

// MARK: - Allowlist

/// The events and properties this client may send (contract C2). Every builder below is checked
/// against it, and the spool refuses an event that does not conform.
public enum TelemetryAllowlist {
    public static let app = "vapor-browser"

    public static let commonProperties: Set<String> = [
        "app", "app_version", "build", "channel", "os", "os_version", "arch", "install_method", "schema_v",
        "$process_person_profile",
    ]

    public static let eventProperties: [String: Set<String>] = [
        "install_first_run": [],
        "app_daily_active": [],
        "command_run": ["command", "exit_class", "duration_bucket"],
        "feature_used": ["feature"],
        "update_checked": ["result"],
        "update_applied": ["from_version", "to_version", "method"],
        "$exception": ["$exception_list", "$exception_fingerprint", "crash_app_version", "handled"],
    ]

    static let enumerated: [String: Set<String>] = [
        "app": [app],
        "channel": ["stable", "beta", "dev"],
        "os": ["macos"],
        "arch": ["aarch64", "x86_64"],
        "install_method": Set(TelemetryInstallMethod.allCases.map(\.rawValue)),
        "method": Set(TelemetryInstallMethod.allCases.map(\.rawValue)),
        "command": TelemetryCommand.names,
        "exit_class": Set(TelemetryExitClass.allCases.map(\.rawValue)),
        "duration_bucket": TelemetryDurationBucket.values,
        "feature": Set(TelemetryFeature.allCases.map(\.rawValue)),
        "result": Set(TelemetryUpdateResult.allCases.map(\.rawValue)),
    ]

    /// Version-shaped values: digits and dots, with an optional prerelease suffix.
    static func isVersion(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 32 else { return false }
        return value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789.-abcdefghijklmnopqrstuvwxyz").contains($0) }
            && value.first?.isNumber == true
    }

    /// Whether `event` names an allowed event, carries only allowed properties, and every
    /// enumerated property holds one of its values.
    public static func conforms(_ event: TelemetryEvent) -> Bool {
        guard let allowed = eventProperties[event.event] else { return false }
        for (key, value) in event.properties {
            guard commonProperties.contains(key) || allowed.contains(key) else { return false }
            if let values = enumerated[key] {
                guard let string = value.stringValue, values.contains(string) else { return false }
            }
            switch key {
            case "app_version", "os_version", "from_version", "to_version", "crash_app_version":
                guard let string = value.stringValue, isVersion(string) else { return false }
            case "build":
                guard let string = value.stringValue, !string.isEmpty, string.allSatisfy(\.isNumber) else { return false }
            case "schema_v":
                guard value == .int(1) else { return false }
            case "$process_person_profile", "handled":
                guard value.boolValue != nil else { return false }
            default:
                break
            }
        }
        for key in commonProperties where event.properties[key] == nil {
            return false
        }
        return true
    }
}

// MARK: - Builders

/// Properties sent with every event.
public struct TelemetryContext: Equatable, Sendable {
    public var appVersion: String
    public var build: String
    public var channel: String
    public var osVersion: String
    public var arch: String
    public var installMethod: TelemetryInstallMethod

    public init(appVersion: String, build: String, channel: String, osVersion: String, arch: String,
                installMethod: TelemetryInstallMethod) {
        self.appVersion = appVersion
        self.build = build
        self.channel = channel
        self.osVersion = osVersion
        self.arch = arch
        self.installMethod = installMethod
    }

    /// `major.minor` only.
    public static func osVersionString(_ version: OperatingSystemVersion) -> String {
        "\(version.majorVersion).\(version.minorVersion)"
    }

    public static var currentArch: String {
        #if arch(arm64)
        return "aarch64"
        #else
        return "x86_64"
        #endif
    }

    var commonProperties: [String: JSONValue] {
        [
            "app": .string(TelemetryAllowlist.app),
            "app_version": .string(appVersion),
            "build": .string(build),
            "channel": .string(channel),
            "os": .string("macos"),
            "os_version": .string(osVersion),
            "arch": .string(arch),
            "install_method": .string(installMethod.rawValue),
            "schema_v": .int(1),
            "$process_person_profile": .bool(false),
        ]
    }
}

public enum TelemetryEvents {
    public static func make(_ name: String, _ properties: [String: JSONValue] = [:], context: TelemetryContext,
                            distinctId: String, now: Date) -> TelemetryEvent {
        var merged = context.commonProperties
        for (key, value) in properties { merged[key] = value }
        return TelemetryEvent(event: name, distinctId: distinctId, timestamp: TelemetryClock.rfc3339(now), properties: merged)
    }

    public static func commandRun(command: String, exitCode: Int32, seconds: TimeInterval) -> (String, [String: JSONValue]) {
        ("command_run", [
            "command": .string(TelemetryCommand.name(for: command)),
            "exit_class": .string(TelemetryExitClass.from(exitCode: exitCode).rawValue),
            "duration_bucket": .string(TelemetryDurationBucket.bucket(seconds: seconds)),
        ])
    }

    public static func featureUsed(_ feature: TelemetryFeature) -> (String, [String: JSONValue]) {
        ("feature_used", ["feature": .string(feature.rawValue)])
    }

    public static func updateChecked(_ result: TelemetryUpdateResult) -> (String, [String: JSONValue]) {
        ("update_checked", ["result": .string(result.rawValue)])
    }

    public static func updateApplied(from: String, to: String, method: TelemetryInstallMethod) -> (String, [String: JSONValue]) {
        ("update_applied", ["from_version": .string(from), "to_version": .string(to), "method": .string(method.rawValue)])
    }
}
