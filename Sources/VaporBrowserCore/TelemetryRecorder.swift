// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Where this app keeps its telemetry state

/// `$XDG_STATE_HOME/vapor-browser/telemetry` or `~/.local/state/vapor-browser/telemetry`:
/// the spool of unsent events and this app's own bookkeeping. The consent file is shared and
/// lives in `~/.config/vapor`.
public struct TelemetryPaths: Equatable, Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func `default`(env: [String: String] = ProcessInfo.processInfo.environment) -> TelemetryPaths {
        let base: URL
        if let xdg = env["XDG_STATE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), xdg.hasPrefix("/") {
            base = URL(fileURLWithPath: xdg, isDirectory: true)
        } else {
            let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser
            base = home.appendingPathComponent(".local/state", isDirectory: true)
        }
        return TelemetryPaths(directory: base.appendingPathComponent("vapor-browser/telemetry", isDirectory: true))
    }

    public var spool: URL { directory.appendingPathComponent("spool", isDirectory: true) }
    public var stateFile: URL { directory.appendingPathComponent("state.json") }
    var lockFile: URL { directory.appendingPathComponent(".lock") }
}

/// This app's bookkeeping, separate from the shared consent file.
public struct TelemetryAppState: Codable, Equatable, Sendable {
    /// The install ID `install_first_run` was last recorded for.
    public var firstRunInstallId: String?
    /// UTC day and install ID of the last `app_daily_active`.
    public var dailyActiveDay: String?
    public var dailyActiveInstallId: String?
    /// Highest stable version seen with permission for this install ID.
    public var lastVersion: String?
    public var versionInstallId: String?
    /// How the pending update is being installed (`sparkle`), set just before Sparkle restarts us.
    public var pendingUpdateMethod: String?
    /// The vapor.town kill switch, cached for 24 hours.
    public var remoteEnabled: Bool?
    public var remoteCheckedAt: Double?
    /// Fingerprint and time of crashes already recorded, so two processes never report one twice.
    public var crashKeys: [String]?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case firstRunInstallId = "first_run_install_id"
        case dailyActiveDay = "daily_active_day"
        case dailyActiveInstallId = "daily_active_install_id"
        case lastVersion = "last_version"
        case versionInstallId = "version_install_id"
        case pendingUpdateMethod = "pending_update_method"
        case remoteEnabled = "remote_enabled"
        case remoteCheckedAt = "remote_checked_at"
        case crashKeys = "crash_keys"
    }
}

// MARK: - Recording

/// Records events into the spool after checking consent, overrides, and the allowlist.
/// The CLI and the daemon record; only the daemon sends (`TelemetryUploader`).
public final class TelemetryRecorder: @unchecked Sendable {
    public static let maxSpooledEvents = 500
    public static let maxSpoolAge: TimeInterval = 30 * 24 * 60 * 60
    public static let remoteConfigTTL: TimeInterval = 24 * 60 * 60

    public let consentStore: TelemetryConsentStore
    public let paths: TelemetryPaths
    public let context: TelemetryContext
    private let baseEnvironment: TelemetryEnvironment
    private let managedDisable: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private let debugSink: @Sendable (String) -> Void

    public init(consentStore: TelemetryConsentStore, paths: TelemetryPaths, environment: TelemetryEnvironment,
                context: TelemetryContext, now: @escaping @Sendable () -> Date = { Date() },
                managedDisable: @escaping @Sendable () -> Bool = { false },
                debugSink: @escaping @Sendable (String) -> Void) {
        self.consentStore = consentStore
        self.paths = paths
        self.baseEnvironment = environment
        self.managedDisable = managedDisable
        self.context = context
        self.now = now
        self.debugSink = debugSink
    }

    // spec[impl telemetry.consent.overrides+2]
    // Managed preferences can change while the service runs.
    private var localEnvironment: TelemetryEnvironment {
        var environment = baseEnvironment
        environment.managedDisable = environment.managedDisable || managedDisable()
        return environment
    }

    /// The environment with the cached kill switch applied.
    public var environment: TelemetryEnvironment {
        var environment = localEnvironment
        let state = loadState()
        // The last successful fetch holds until the next one; a failed fetch changes nothing.
        if let enabled = state.remoteEnabled { environment.remoteEnabled = enabled }
        return environment
    }

    public func currentState() -> TelemetryState {
        TelemetryPolicy.state(file: consentStore.read(), environment: environment)
    }

    /// Whether the first-run notice should be shown now. Creates the consent file only when it
    /// is missing and no override applies; an overridden run leaves nothing behind.
    public func noticeNeeded(interactive: Bool) -> Bool {
        let environment = localEnvironment
        guard interactive, TelemetryPolicy.state(file: consentStore.read(), environment: environment) == .awaitingNotice else { return false }
        guard let consent = try? consentStore.loadOrCreate(now: now()) else { return false }
        return TelemetryPolicy.shouldShowNotice(consent: consent, environment: environment, interactive: interactive)
    }

    /// Records that a person could see the notice. Call only once it was printed to a terminal
    /// or the person dismissed it or kept it in view.
    public func markNoticeSeen() {
        _ = try? consentStore.markNoticeShown(now: now())
    }

    /// For a terminal: prints the notice through `display`, then records that it was seen.
    @discardableResult
    public func showNoticeIfNeeded(interactive: Bool, display: () -> Void) -> Bool {
        guard noticeNeeded(interactive: interactive) else { return false }
        display()
        markNoticeSeen()
        return true
    }

    /// Records a crash once, even when the service and a desktop window both receive it.
    public func recordCrash(_ crash: CrashReportInput) {
        let properties = CrashReportBuilder.exceptionProperties(crash)
        guard case .string(let fingerprint)? = properties["$exception_fingerprint"] else { return }
        let key = fingerprint + "|" + (crash.occurredAt.map { String(Int($0.timeIntervalSince1970)) } ?? "?")
        var isNew = false
        withLockedState { state in
            var seen = state.crashKeys ?? []
            guard !seen.contains(key) else { return }
            seen.append(key)
            state.crashKeys = Array(seen.suffix(50))
            isNew = true
        }
        if isNew { record("$exception", properties) }
    }

    // spec[impl telemetry.identity.re-enable-rotates]
    /// A delayed feature must be allowed both at the action and at the write.
    /// Keep the generation inside the recorder, never in handoff or UI state.
    public func prepareFeature(_ feature: TelemetryFeature) -> (@Sendable () -> Void)? {
        guard let consent = consentStore.load(),
              TelemetryPolicy.state(consent: consent, environment: environment).records else { return nil }
        let generation = consent.installId
        return { [self] in
            let (name, properties) = TelemetryEvents.featureUsed(feature)
            record(name, properties, generation: generation)
        }
    }

    fileprivate var sendingGeneration: String? {
        guard let consent = consentStore.load(),
              TelemetryPolicy.state(consent: consent, environment: environment).sends else { return nil }
        return consent.installId
    }

    // spec[impl telemetry.consent.notice-first]
    // spec[impl telemetry.consent.remote-off]
    // Only a locally permitted client can check for recovery after a remote stop.
    // Uploads obey the last valid response until that check succeeds.
    fileprivate var configGeneration: String? {
        guard let consent = consentStore.load(),
              TelemetryPolicy.state(consent: consent, environment: localEnvironment).sends else { return nil }
        return consent.installId
    }

    /// Records one event. Also records `install_first_run` and `app_daily_active` when due.
    public func record(_ name: String, _ properties: [String: JSONValue] = [:]) {
        record(name, properties, generation: nil)
    }

    private func record(_ name: String, _ properties: [String: JSONValue], generation: String?) {
        guard let consent = consentStore.load(), generation == nil || consent.installId == generation else { return }
        let state = TelemetryPolicy.state(consent: consent, environment: environment)
        guard state.records else { return }
        var pending: [(String, [String: JSONValue])] = []
        withLockedState { appState in
            // The first notice can appear after the service started.
            if state.sends && appState.versionInstallId != consent.installId {
                appState.versionInstallId = consent.installId
                appState.lastVersion = context.appVersion
                appState.pendingUpdateMethod = nil
            }
            if appState.firstRunInstallId != consent.installId {
                appState.firstRunInstallId = consent.installId
                pending.append(("install_first_run", [:]))
            }
            let today = TelemetryClock.utcDay(now())
            if appState.dailyActiveDay != today || appState.dailyActiveInstallId != consent.installId {
                appState.dailyActiveDay = today
                appState.dailyActiveInstallId = consent.installId
                pending.append(("app_daily_active", [:]))
            }
        }
        // `app_daily_active` is recorded only when due, above.
        if name != "app_daily_active" { pending.append((name, properties)) }
        for (eventName, eventProperties) in pending {
            let event = TelemetryEvents.make(eventName, eventProperties, context: context,
                                             distinctId: consent.installId, now: now())
            emit(event, state: state)
        }
    }

    /// Records `app_daily_active` (and `install_first_run`) if not yet recorded today.
    public func recordDailyActive() {
        record("app_daily_active")
    }

    private static func stableRelease(_ version: String) -> [UInt32]? {
        guard version.utf8.count <= 32 else { return nil }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ (1...9).contains($0.utf8.count) }) else { return nil }
        let numbers = parts.compactMap { UInt32($0) }
        guard numbers.map(String.init).joined(separator: ".") == version else { return nil }
        return numbers
    }

    // spec[impl telemetry.identity.re-enable-rotates]
    /// A rollback or opening an older bundled copy must not count as an upgrade.
    public func noteRunningVersion(_ version: String, fallbackMethod: TelemetryInstallMethod) {
        let generation = sendingGeneration
        var previous: String?
        var method = fallbackMethod
        withLockedState { state in
            defer { state.pendingUpdateMethod = nil }
            guard let generation else {
                state.lastVersion = nil
                state.versionInstallId = nil
                return
            }
            guard let current = Self.stableRelease(version) else { return }
            if state.versionInstallId == generation, let last = state.lastVersion, let prior = Self.stableRelease(last) {
                guard prior.lexicographicallyPrecedes(current) else { return }
                previous = last
                if let pendingMethod = state.pendingUpdateMethod.flatMap(TelemetryInstallMethod.init(rawValue:)) {
                    method = pendingMethod
                }
            }
            state.lastVersion = version
            state.versionInstallId = generation
        }
        if let previous, let generation {
            let (name, properties) = TelemetryEvents.updateApplied(from: previous, to: version, method: method)
            record(name, properties, generation: generation)
        }
    }

    /// Remembers that Sparkle is about to install, so the next start reports `method: sparkle`.
    public func notePendingUpdate(method: TelemetryInstallMethod) {
        guard let generation = sendingGeneration else { return }
        withLockedState { state in
            if state.versionInstallId == generation { state.pendingUpdateMethod = method.rawValue }
        }
    }

    public func storeRemoteConfig(enabled: Bool) {
        withLockedState { state in
            state.remoteEnabled = enabled
            state.remoteCheckedAt = now().timeIntervalSince1970
        }
        if !enabled { purgeSpool() }
    }

    public var remoteConfigIsStale: Bool {
        guard let checked = loadState().remoteCheckedAt else { return true }
        return now().timeIntervalSince1970 - checked >= Self.remoteConfigTTL
    }

    /// Deletes every unsent event (after `disable`, or when the kill switch is off).
    public func purgeSpool() {
        try? FileManager.default.removeItem(at: paths.spool)
    }

    // MARK: Spool

    private func emit(_ event: TelemetryEvent, state: TelemetryState) {
        guard TelemetryAllowlist.conforms(event) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(event) else { return }
        if state == .debugPrint {
            debugSink(String(decoding: data, as: UTF8.self))
            return
        }
        guard state == .on else { return }
        writeToSpool(data, event: event)
    }

    private func writeToSpool(_ data: Data, event: TelemetryEvent) {
        let fm = FileManager.default
        try? fm.createDirectory(at: paths.spool, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let existing = (try? fm.contentsOfDirectory(atPath: paths.spool.path)) ?? []
        guard existing.count < Self.maxSpooledEvents else { return }
        let stamp = String(format: "%013.0f", now().timeIntervalSince1970 * 1000)
        let name = "\(stamp)-\(event.uuid).json"
        let temp = paths.spool.appendingPathComponent(".\(name).tmp")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temp.path, paths.spool.appendingPathComponent(name).path) != 0 {
            try? fm.removeItem(at: temp)
        }
    }

    /// Unsent events, oldest first; stale or unreadable files are removed.
    public func spooledEvents() -> [(url: URL, data: Data)] {
        spooledEvents(generation: nil)
    }

    fileprivate func spooledEvents(generation: String?) -> [(url: URL, data: Data)] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: paths.spool.path) else { return [] }
        // List first. No newly enabled writer can have placed an event in this
        // snapshot if the old generation is current after the directory read.
        if let generation, sendingGeneration != generation { return [] }
        var result: [(URL, Data)] = []
        let cutoff = now().timeIntervalSince1970 - Self.maxSpoolAge
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let url = paths.spool.appendingPathComponent(name)
            let stampMs = Double(name.prefix(13)) ?? 0
            // What is sent is re-encoded from the decoded, allowlisted event, never the raw bytes.
            guard stampMs / 1000 >= cutoff, let raw = try? Data(contentsOf: url),
                  let event = try? JSONDecoder().decode(TelemetryEvent.self, from: raw),
                  generation == nil || event.distinctId == generation,
                  TelemetryAllowlist.conforms(event),
                  let data = try? encoder.encode(event)
            else {
                try? fm.removeItem(at: url)
                continue
            }
            result.append((url, data))
        }
        return result
    }

    /// A non-blocking lock held while sending, so two processes never send the same events.
    final class FlushLock {
        private let fd: Int32
        init(fd: Int32) { self.fd = fd }
        func release() {
            flock(fd, LOCK_UN)
            close(fd)
        }
    }

    func tryFlushLock() -> FlushLock? {
        try? FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(paths.directory.appendingPathComponent(".flush.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return FlushLock(fd: fd)
    }

    // MARK: State file

    public func loadState() -> TelemetryAppState {
        guard let data = try? Data(contentsOf: paths.stateFile),
              let state = try? JSONDecoder().decode(TelemetryAppState.self, from: data)
        else {
            return TelemetryAppState()
        }
        return state
    }

    private func withLockedState(_ change: (inout TelemetryAppState) -> Void) {
        let fm = FileManager.default
        try? fm.createDirectory(at: paths.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(paths.lockFile.path, O_CREAT | O_RDWR, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer {
            if fd >= 0 {
                flock(fd, LOCK_UN)
                close(fd)
            }
        }
        var state = loadState()
        change(&state)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(state) else { return }
        let temp = paths.directory.appendingPathComponent(".state.\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temp.path, paths.stateFile.path) != 0 { try? fm.removeItem(at: temp) }
    }
}

// MARK: - Sending

/// Sends spooled events to `https://vapor.town/t/batch` in PostHog batch format. Only the daemon
/// sends. A failed send keeps the events for the next attempt.
public struct TelemetryUploader: Sendable {
    public static let batchURL = URL(string: "https://vapor.town/t/batch")!
    public static let configURL = URL(string: "https://vapor.town/t/config")!
    public static let maxBatchEvents = 100
    public static let maxBatchBytes = 256 * 1024

    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    let transport: Transport

    public init(transport: @escaping Transport = TelemetryUploader.urlSessionTransport) {
        self.transport = transport
    }

    // spec[impl telemetry.proxy.only-destination]
    final class RejectRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public static let urlSessionTransport: Transport = { request in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Groups spooled event files into batches under both limits.
    public static func batches(_ events: [(url: URL, data: Data)]) -> [[(url: URL, data: Data)]] {
        var result: [[(url: URL, data: Data)]] = []
        var current: [(url: URL, data: Data)] = []
        var bytes = 16
        for event in events {
            if event.data.count + 16 > maxBatchBytes { continue }
            if current.count == maxBatchEvents || bytes + event.data.count + 1 > maxBatchBytes {
                result.append(current)
                current = []
                bytes = 16
            }
            current.append(event)
            bytes += event.data.count + 1
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Sends what is spooled when telemetry is on. Returns the number of events delivered.
    @discardableResult
    public func flush(_ recorder: TelemetryRecorder) async -> Int {
        let state = recorder.currentState()
        guard state.sends else {
            if case .off = state { recorder.purgeSpool() }
            return 0
        }
        // The service and a desktop window may both run: one sender at a time.
        guard let lock = recorder.tryFlushLock() else { return 0 }
        defer { lock.release() }
        var delivered = 0
        guard let generation = recorder.sendingGeneration else { return 0 }
        for batch in Self.batches(recorder.spooledEvents(generation: generation)) {
            var body = Data("{\"batch\":[".utf8)
            body.append(contentsOf: batch.map(\.data).joined(separator: Data(",".utf8)))
            body.append(contentsOf: Data("]}".utf8))
            var request = URLRequest(url: Self.batchURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // The proxy can report backpressure or upstream failure. A retry reuses
            // the spooled UUIDs so a lost response cannot create new events.
            request.setValue("1", forHTTPHeaderField: "X-Vapor-Confirm")
            request.httpBody = body
            guard recorder.sendingGeneration == generation,
                  let (_, status) = try? await transport(request) else { break }
            // 4xx other than rate limiting will never succeed: drop rather than resend forever.
            guard (200..<300).contains(status) || ((400..<500).contains(status) && status != 429) else { break }
            for event in batch { try? FileManager.default.removeItem(at: event.url) }
            if (200..<300).contains(status) { delivered += batch.count }
        }
        return delivered
    }

    /// Reads the vapor.town kill switch once a day. A failed fetch changes nothing.
    public func refreshRemoteConfig(_ recorder: TelemetryRecorder) async {
        struct Config: Decodable { let enabled: Bool }
        guard recorder.remoteConfigIsStale, let generation = recorder.configGeneration else { return }
        var request = URLRequest(url: Self.configURL)
        request.httpMethod = "GET"
        guard let (data, status) = try? await transport(request), (200..<300).contains(status),
              let config = try? JSONDecoder().decode(Config.self, from: data),
              recorder.configGeneration == generation
        else {
            return
        }
        recorder.storeRemoteConfig(enabled: config.enabled)
    }
}
