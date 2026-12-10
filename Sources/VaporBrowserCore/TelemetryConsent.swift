// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Consent file shared by every local Vapor client

/// `~/.config/vapor/telemetry.json`, shared with the `vapor` CLI and the other local Vapor clients.
///
/// Unknown keys written by another client are kept on every write.
public struct TelemetryConsent: Equatable, Sendable {
    public static let schemaVersion = 1

    public var schema: Int
    public var enabled: Bool
    public var installId: String
    /// 32 random bytes, hex. Used only to hash grouping keys locally; never sent.
    public var salt: String
    public var noticeShownAt: String?
    public var updatedAt: String

    public init(schema: Int = TelemetryConsent.schemaVersion, enabled: Bool, installId: String, salt: String,
                noticeShownAt: String?, updatedAt: String) {
        self.schema = schema
        self.enabled = enabled
        self.installId = installId
        self.salt = salt
        self.noticeShownAt = noticeShownAt
        self.updatedAt = updatedAt
    }

    /// A new file: on, with a fresh identity, and the notice not yet shown.
    public static func fresh(now: Date) -> TelemetryConsent {
        TelemetryConsent(enabled: true, installId: newInstallId(), salt: newSalt(), noticeShownAt: nil,
                         updatedAt: TelemetryClock.rfc3339(now))
    }

    public static func newInstallId() -> String { UUID().uuidString.lowercased() }

    public static func newSalt() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        var generator = SystemRandomNumberGenerator()
        for index in bytes.indices { bytes[index] = generator.next() }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    var dictionary: [String: Any] {
        [
            "schema": schema,
            "enabled": enabled,
            "install_id": installId,
            "salt": salt,
            "notice_shown_at": noticeShownAt.map { $0 as Any } ?? NSNull(),
            "updated_at": updatedAt,
        ]
    }

    init?(dictionary: [String: Any]) {
        guard let enabled = dictionary["enabled"] as? Bool,
              let installId = dictionary["install_id"] as? String, !installId.isEmpty,
              let salt = dictionary["salt"] as? String, !salt.isEmpty
        else {
            return nil
        }
        self.schema = (dictionary["schema"] as? Int) ?? Self.schemaVersion
        self.enabled = enabled
        self.installId = installId
        self.salt = salt
        self.noticeShownAt = dictionary["notice_shown_at"] as? String
        self.updatedAt = (dictionary["updated_at"] as? String) ?? ""
    }
}

public enum TelemetryClock {
    // ISO8601DateFormatter is thread-safe; building one per event is the slow part.
    nonisolated(unsafe) private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public static func rfc3339(_ date: Date) -> String {
        formatter.string(from: date)
    }

    /// `YYYY-MM-DD` in UTC.
    public static func utcDay(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

public enum TelemetryConsentFile: Equatable, Sendable {
    case missing
    /// Present but not JSON, or without `enabled`, `install_id`, and `salt`. Telemetry is off and
    /// the file is never overwritten except by `telemetry enable` or `telemetry reset`.
    case unreadable
    case valid(TelemetryConsent)
}

public enum TelemetryConsentError: Error, LocalizedError, Equatable {
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path):
            return "\(path) cannot be read; run `vapor-browser telemetry enable` or `telemetry reset` to replace it"
        }
    }
}

/// Reads and writes the consent file. Writes are atomic (temporary file, then rename) with mode 0600.
public struct TelemetryConsentStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `$XDG_CONFIG_HOME/vapor/telemetry.json`, else `~/.config/vapor/telemetry.json` (macOS too).
    public static func defaultFileURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base: URL
        if let xdg = env["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), xdg.hasPrefix("/") {
            base = URL(fileURLWithPath: xdg, isDirectory: true)
        } else {
            let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser
            base = home.appendingPathComponent(".config", isDirectory: true)
        }
        return base.appendingPathComponent("vapor", isDirectory: true)
            .appendingPathComponent("telemetry.json", isDirectory: false)
    }

    /// What is on disk. Never creates or changes the file.
    public func read() -> TelemetryConsentFile {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .missing }
        guard let raw = loadRaw(), let consent = TelemetryConsent(dictionary: raw) else { return .unreadable }
        return .valid(consent)
    }

    /// The consent on disk, or nil when the file is missing or unreadable. Never creates it.
    public func load() -> TelemetryConsent? {
        if case .valid(let consent) = read() { return consent }
        return nil
    }

    /// The consent on disk, creating a fresh file when none exists. An unreadable file is left
    /// alone (telemetry stays off) and nil is returned.
    @discardableResult
    public func loadOrCreate(now: Date = Date()) throws -> TelemetryConsent? {
        try withLock {
            switch read() {
            case .valid(let consent): return consent
            case .unreadable: return nil
            case .missing:
                let fresh = TelemetryConsent.fresh(now: now)
                try write(fresh.dictionary)
                return fresh
            }
        }
    }

    /// `disable`: keep the file and identity, stop sending.
    @discardableResult
    public func disable(now: Date = Date()) throws -> TelemetryConsent {
        try mutate(now: now, replaceUnreadable: false) { $0.enabled = false }
    }

    /// `enable`: on again, with a new identity so earlier events cannot be joined to later ones.
    /// Replaces an unreadable file.
    @discardableResult
    public func enable(now: Date = Date()) throws -> TelemetryConsent {
        try mutate(now: now, replaceUnreadable: true) {
            $0.enabled = true
            $0.installId = TelemetryConsent.newInstallId()
            $0.salt = TelemetryConsent.newSalt()
        }
    }

    /// `reset`: a new identity; the on or off choice is kept. Replaces an unreadable file.
    @discardableResult
    public func reset(now: Date = Date()) throws -> TelemetryConsent {
        try mutate(now: now, replaceUnreadable: true) {
            $0.installId = TelemetryConsent.newInstallId()
            $0.salt = TelemetryConsent.newSalt()
        }
    }

    /// Records that a person saw the notice. Idempotent: the first time is kept.
    @discardableResult
    public func markNoticeShown(now: Date = Date()) throws -> TelemetryConsent {
        try mutate(now: now, replaceUnreadable: false) { consent in
            if consent.noticeShownAt == nil { consent.noticeShownAt = TelemetryClock.rfc3339(now) }
        }
    }

    /// `telemetry.lock` beside the consent file. Every writer of every Vapor client holds it
    /// around its read-modify-write; readers do not need it.
    public var lockURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent("telemetry.lock") }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private func mutate(now: Date, replaceUnreadable: Bool,
                        _ change: (inout TelemetryConsent) -> Void) throws -> TelemetryConsent {
        try withLock {
            var raw: [String: Any]
            var consent: TelemetryConsent
            switch read() {
            case .valid(let existing):
                raw = loadRaw() ?? [:]
                consent = existing
            case .missing:
                raw = [:]
                consent = TelemetryConsent.fresh(now: now)
            case .unreadable:
                guard replaceUnreadable else { throw TelemetryConsentError.unreadable(fileURL.path) }
                raw = [:]
                consent = TelemetryConsent.fresh(now: now)
            }
            change(&consent)
            consent.updatedAt = TelemetryClock.rfc3339(now)
            for (key, value) in consent.dictionary { raw[key] = value }
            try write(raw)
            return consent
        }
    }

    private func loadRaw() -> [String: Any]? {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return object
    }

    private func encoded(_ raw: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys])
        data.append(0x0A)
        return data
    }

    private func temporaryFile(with data: Data) throws -> URL {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temp = directory.appendingPathComponent(".telemetry.json.\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return temp
    }

    private func write(_ raw: [String: Any]) throws {
        let temp = try temporaryFile(with: try encoded(raw))
        guard rename(temp.path, fileURL.path) == 0 else {
            try? FileManager.default.removeItem(at: temp)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

// MARK: - Whether events may be recorded and sent

/// Why telemetry is off for this process.
public enum TelemetryOffReason: String, Equatable, Sendable, CaseIterable {
    case disabledInFile = "disabled (vapor-browser telemetry disable)"
    case environmentVariable = "VAPOR_TELEMETRY_DISABLED is set"
    case doNotTrack = "DO_NOT_TRACK is set"
    case continuousIntegration = "CI is set"
    case developmentBuild = "debug or test build"
    case unofficialBuild = "not an official vaportown release build"
    case managedPreference = "managed preference town.vapor DisableTelemetry"
    case remoteSwitch = "turned off at vapor.town"
    case unreadableFile = "telemetry.json cannot be read (run `vapor-browser telemetry enable` to replace it)"
}

public enum TelemetryState: Equatable, Sendable {
    /// Record and send.
    case on
    /// Record and print each event to stderr or the log; send nothing.
    case debugPrint
    /// The notice has not been shown: record nothing and send nothing.
    case awaitingNotice
    case off([TelemetryOffReason])

    public var records: Bool { self == .on || self == .debugPrint }
    public var sends: Bool { self == .on }
}

/// Everything about this process that can turn telemetry off, gathered once at start.
public struct TelemetryEnvironment: Equatable, Sendable {
    public var variables: [String: String]
    public var isOfficialBuild: Bool
    public var isDebugBuild: Bool
    public var managedDisable: Bool
    public var remoteEnabled: Bool

    public init(variables: [String: String], isOfficialBuild: Bool, isDebugBuild: Bool,
                managedDisable: Bool, remoteEnabled: Bool = true) {
        self.variables = variables
        self.isOfficialBuild = isOfficialBuild
        self.isDebugBuild = isDebugBuild
        self.managedDisable = managedDisable
        self.remoteEnabled = remoteEnabled
    }

    public var debugRequested: Bool { TelemetryPolicy.isTruthy(variables["VAPOR_TELEMETRY_DEBUG"]) }
}

public enum TelemetryPolicy {
    /// `1`, `true`, `yes`, or any other non-empty value except `0` and `false`.
    public static func isTruthy(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return false }
        return !["0", "false", "no", "off"].contains(value.lowercased())
    }

    /// Overrides that apply whatever the file says. Checked at every process start.
    public static func overrides(_ environment: TelemetryEnvironment) -> [TelemetryOffReason] {
        var reasons: [TelemetryOffReason] = []
        let vars = environment.variables
        if isTruthy(vars["VAPOR_TELEMETRY_DISABLED"]) { reasons.append(.environmentVariable) }
        if isTruthy(vars["DO_NOT_TRACK"]) { reasons.append(.doNotTrack) }
        if vars["CI"] != nil { reasons.append(.continuousIntegration) }
        if environment.isDebugBuild { reasons.append(.developmentBuild) }
        if !environment.isOfficialBuild { reasons.append(.unofficialBuild) }
        if environment.managedDisable { reasons.append(.managedPreference) }
        if !environment.remoteEnabled { reasons.append(.remoteSwitch) }
        return reasons
    }

    /// The effective state. `VAPOR_TELEMETRY_DEBUG=1` lets a development build print events so
    /// they can be inspected; it never lets one send. Every other override still applies.
    public static func state(consent: TelemetryConsent?, environment: TelemetryEnvironment) -> TelemetryState {
        var reasons = overrides(environment)
        if let consent, !consent.enabled { reasons.insert(.disabledInFile, at: 0) }
        let debug = environment.debugRequested
        if debug { reasons.removeAll { $0 == .developmentBuild || $0 == .unofficialBuild } }
        if !reasons.isEmpty { return .off(reasons) }
        guard let consent, consent.noticeShownAt != nil else { return .awaitingNotice }
        return debug ? .debugPrint : .on
    }

    /// The effective state from what is on disk: an unreadable file is off.
    public static func state(file: TelemetryConsentFile, environment: TelemetryEnvironment) -> TelemetryState {
        switch file {
        case .valid(let consent): return state(consent: consent, environment: environment)
        case .missing: return state(consent: nil, environment: environment)
        case .unreadable:
            var reasons = overrides(environment)
            if environment.debugRequested { reasons.removeAll { $0 == .developmentBuild || $0 == .unofficialBuild } }
            return .off([.unreadableFile] + reasons)
        }
    }

    /// Whether this process should show the first-run notice now: telemetry would otherwise be
    /// on, the notice was never shown, and a person can see it.
    public static func shouldShowNotice(consent: TelemetryConsent?, environment: TelemetryEnvironment,
                                        interactive: Bool) -> Bool {
        interactive && state(consent: consent, environment: environment) == .awaitingNotice
    }

    public static let noticeLines = [
        "Vapor Browser sends anonymous usage counts, update results, and crash reports to vapor.town.",
        "It never sends URLs, page content, selectors, profile names, or anything you type.",
        "Turn it off with `vapor-browser telemetry disable` or VAPOR_TELEMETRY_DISABLED=1.",
        "Details: https://github.com/vaportown/vapor-browser#telemetry",
    ]

    /// One line for the desktop window's status row.
    public static let noticeShort =
        "Vapor Browser sends anonymous usage counts and crash reports to vapor.town, never URLs or page content. Turn it off: vapor-browser telemetry disable"
}
