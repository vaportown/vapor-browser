// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Darwin
import Foundation

public enum CapabilityPhase: String, Codable, Sendable {
    case read, prepare, confirm, reconcile, recover, capture
}

public enum CapabilityOutcome: String, Codable, Sendable {
    case success, prepared, cancelled, unavailable, drift, failed, unknown
    case signIn = "sign_in"
    case rateLimited = "rate_limited"
    case serviceError = "service_error"
    case wrongViewer = "wrong_viewer"

    fileprivate var attemptSucceeded: Bool? {
        switch self {
        case .success, .prepared: true
        case .cancelled, .signIn, .unavailable, .wrongViewer: nil
        case .rateLimited, .serviceError, .drift, .failed, .unknown: false
        }
    }
}

public struct CapabilityPacing: Sendable, Equatable {
    public static let standard = Self(enabled: true)
    static let testing = Self(enabled: false)
    fileprivate let enabled: Bool

    /// How long a page that looks signed out gets to settle before the probe runs again.
    var signedOutSettleMs: Int { enabled ? 1_500 : 0 }

    fileprivate func gap(_ phase: CapabilityPhase) -> Int64 {
        guard enabled, phase != .recover else { return 0 }
        return phase == .confirm ? 5_000 : 2_000
    }

    fileprivate func cooldown(_ outcome: CapabilityOutcome, failures: Int64, retryAfterMs: UInt64?) -> Int64 {
        guard enabled else { return 0 }
        let base: Int64
        switch outcome {
        case .rateLimited, .unknown, .drift, .signIn: base = 60_000
        case .failed, .serviceError: base = 30_000
        default: base = 0
        }
        let backoff = min(1_800_000, base << min(6, max(0, failures - 1)))
        return max(backoff, Int64(clamping: retryAfterMs ?? 0))
    }
}

public struct CapabilityDeferral: LocalizedError, Sendable, Equatable {
    public let retryAfterMs: UInt64?
    public let spacingOnly: Bool

    public var errorDescription: String? {
        guard let retryAfterMs else {
            return "Another operation is using this account. Wait for it to finish before trying again."
        }
        return "Vapor Browser paused operations on this account. Wait at least \(retryAfterMs) ms before trying again."
    }
}

/// An ephemeral data store belongs to just one tab. Its wait time and activity
/// stay with that tab and never enter the history database.
@MainActor
public final class EphemeralCapturePacing {
    private var active = false
    private var deadline = ContinuousClock.now
    private var failures: Int64 = 0

    public init() {}

    public func scroll(_ action: @MainActor () async throws -> Void) async throws {
        guard !active else { throw CapabilityDeferral(retryAfterMs: nil, spacingOnly: false) }
        let remaining = ContinuousClock.now.duration(to: deadline)
        if remaining > .zero {
            let (seconds, attoseconds) = remaining.components
            let ms = UInt64(seconds) * 1_000 + UInt64(attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
            throw CapabilityDeferral(retryAfterMs: ms, spacingOnly: failures == 0)
        }
        active = true
        defer { active = false }
        let policy = CapabilityPacing.standard
        do {
            try await action()
            failures = 0
            deadline = .now + .milliseconds(policy.gap(.capture))
        } catch {
            let outcome = CapabilityOutcome.classify(error)
            if outcome.attemptSucceeded == false || outcome == .signIn { failures = min(failures, 6) + 1 }
            let wait = policy.cooldown(
                outcome, failures: failures, retryAfterMs: (error as? CapabilityHTTPStop)?.retryAfterMs
            )
            deadline = .now + .milliseconds(max(policy.gap(.capture), wait))
            throw error
        }
    }
}

/// The most recent 100 observations of one operation, revision, and phase in this profile.
public struct CapabilityHealth: Codable, Equatable, Sendable {
    public static let reportLimit = 128

    public let profile: String
    public let site: String
    public let capability: CapabilityId
    public let revision: String
    public let phase: CapabilityPhase
    public let lastOutcome: CapabilityOutcome
    public let lastAtMs: UInt64
    public let observations: Int
    public let attempts: Int
    public let successes: Int
    public let successRate: Double?
    public let degraded: Int
    public let drift: Int
    public let rejectedProjections: [String: Int]
    public let changedInputs: [String: Int]
    public let lastSuccessAtMs: UInt64?
    public let lastFailureAtMs: UInt64?
    public let consecutiveFailures: Int
    public let outcomes: [String: Int]
    public let nextAllowedAtMs: UInt64
    public let cooldownUntilMs: UInt64?
    public let retryAfterMs: UInt64
}

extension HistorySQLite {
    static let capabilityHealthSchema = """
        CREATE TABLE IF NOT EXISTS site_operation_limits(
            scope TEXT PRIMARY KEY, deadline INTEGER NOT NULL CHECK(deadline >= 0),
            cooldown INTEGER NOT NULL, failures INTEGER NOT NULL CHECK(failures >= 0), updated INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS operation_limits_age ON site_operation_limits(updated);
        CREATE TABLE IF NOT EXISTS site_operation_aliases(
            scope TEXT NOT NULL, site TEXT NOT NULL, viewer TEXT NOT NULL, updated INTEGER NOT NULL,
            PRIMARY KEY(scope, site, viewer)
        );
        CREATE INDEX IF NOT EXISTS operation_aliases_age ON site_operation_aliases(updated);
        CREATE INDEX IF NOT EXISTS operation_aliases_viewer ON site_operation_aliases(viewer, scope, site);
        CREATE TABLE IF NOT EXISTS site_operation_samples(
            id INTEGER PRIMARY KEY, profile TEXT NOT NULL, site TEXT NOT NULL, capability TEXT NOT NULL,
            revision TEXT NOT NULL, phase TEXT NOT NULL, outcome TEXT NOT NULL,
            degraded INTEGER NOT NULL, observed INTEGER NOT NULL CHECK(observed >= 0),
            projections TEXT NOT NULL DEFAULT '[]'
        );
        CREATE INDEX IF NOT EXISTS operation_samples_age ON site_operation_samples(observed);
        CREATE INDEX IF NOT EXISTS operation_samples_group
            ON site_operation_samples(profile, site, capability, revision, phase, id);
        """
}

private struct OperationScope {
    let profile: String
    let site: String
    let primary: String
    private let family: String

    // spec[impl view.browser.profile-isolated+2]
    init(profile: String, origin: String) throws {
        let normalized = try StoreId.normalizeProfile(profile)
        guard let url = URL(string: origin), try LearnedWorkflow.origin(of: url) == origin,
              let host = url.host?.lowercased(), !host.isEmpty, host.utf8.count <= 254 else {
            throw SiteCapabilityProblem("Use the operation's HTTP or HTTPS origin without a path.")
        }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !name.isEmpty, !name.contains("..") else {
            throw SiteCapabilityProblem("Use the operation's site name.")
        }
        let domain = SiteCapabilityOriginPolicy.isIPLiteralHost(name) ? name : PublicSuffixList.registrableDomain(of: name)
        self.init(normalizedProfile: normalized, site: domain ?? name)
    }

    // Group timing across linked sites. Each site keeps its own WebKit origin and health results.
    init(normalizedProfile: String, site: String) {
        profile = normalizedProfile
        self.site = site
        switch site {
        case "instagram.com", "threads.com", "threads.net": family = "instagram.com"
        default: family = site
        }
        primary = LearnedWorkflow.digest("\(family)\u{0}profile\u{0}\(profile)")
    }

    func viewers(_ snapshot: ViewerSubjectSnapshot) throws -> Set<String> {
        guard !snapshot.signedOut else { return [] }
        let observed = try OperationScope(profile: profile, origin: snapshot.origin)
        guard observed.family == family else {
            throw SiteCapabilityProblem("The site changed. Check the active account before continuing.")
        }
        var aliases: Set<String> = []
        for identifier in [snapshot.handle, snapshot.subject].compactMap({ $0 }) {
            var value = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if value.hasPrefix("@") { value.removeFirst() }
            guard !value.isEmpty else { continue }
            guard value.utf8.count <= 255, value.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw SiteCapabilityProblem("The site returned an invalid account identifier. Check the active account.")
            }
            aliases.insert(LearnedWorkflow.digest("\(family)\u{0}viewer\u{0}\(value)"))
        }
        return aliases
    }
}

/// A process losing its descriptor releases the lock, even if it was waiting for a person.
private final class OperationLock {
    let descriptor: Int32

    init(directory: URL, name: String) throws {
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw CocoaError(.fileLocking) }
        defer { close(dir) }
        let file = openat(dir, ".op-\(name)", O_RDWR | O_CREAT | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw CocoaError(.fileLocking) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(file)
            throw CocoaError(.fileLocking)
        }
        if flock(file, LOCK_EX | LOCK_NB) != 0 {
            let busy = errno == EWOULDBLOCK
            close(file)
            if busy { throw CapabilityDeferral(retryAfterMs: nil, spacingOnly: false) }
            throw CocoaError(.fileLocking)
        }
        descriptor = file
    }

    deinit { close(descriptor) }
}

/// Only the issuing history actor touches mutable state, after verifying the immutable owner.
public final class CapabilityPermit: @unchecked Sendable {
    fileprivate let owner: BrowserHistoryStore
    private let lockDirectory: URL
    fileprivate let scope: OperationScope
    fileprivate let capability: CapabilityId
    fileprivate let revision: String
    fileprivate let phase: CapabilityPhase
    fileprivate let policy: CapabilityPacing
    fileprivate var latest: Int64
    fileprivate var heldAliases: Set<String> = []
    fileprivate var verifiedAliases: Set<String>?
    fileprivate var projections: [CapabilityProjection] = []
    fileprivate var locks: [String: OperationLock] = [:]
    fileprivate var deferred = false
    fileprivate var stopReserved = false

    fileprivate init(owner: BrowserHistoryStore, lockDirectory: URL, scope: OperationScope,
                     capability: CapabilityId, revision: String, phase: CapabilityPhase,
                     policy: CapabilityPacing, started: Int64) {
        self.owner = owner
        self.lockDirectory = lockDirectory
        self.scope = scope
        self.capability = capability
        self.revision = revision
        self.phase = phase
        self.policy = policy
        self.latest = started
    }

    // The transaction acquires additional locks without calling back into the store.
    // Resolve the directory once so all locks on this permit use the same location.
    fileprivate func acquire(_ keys: Set<String>) throws {
        for key in keys {
            // Bound the set of permanent lock files. Unlinking a lock can let a second inode
            // guard the same account. A collision only makes unrelated operations take turns.
            let stripe = String(key.prefix(4))
            if locks[stripe] == nil {
                locks[stripe] = try OperationLock(directory: lockDirectory, name: stripe)
            }
        }
    }

    fileprivate var keys: Set<String> { (verifiedAliases ?? heldAliases).union([scope.primary]) }
}

private struct OperationLimit {
    var deadline: Int64 = 0
    var cooldown = false
    var failures: Int64 = 0

    func failures(after outcome: CapabilityOutcome) -> Int64 {
        if outcome.attemptSucceeded == true { return 0 }
        if outcome.attemptSucceeded == false || outcome == .signIn { return min(6, failures) + 1 }
        return failures
    }

    mutating func extend(from now: Int64, gap: Int64, wait: Int64) {
        let next = now + min(Int64.max - now, max(gap, wait))
        guard next > deadline || (next == deadline && wait > gap) else { return }
        deadline = next
        cooldown = wait > gap
    }

    func deferral(at now: Int64) -> CapabilityDeferral? {
        guard deadline > now else { return nil }
        return CapabilityDeferral(retryAfterMs: UInt64(deadline - now), spacingOnly: !cooldown)
    }
}

extension BrowserHistoryStore {
    /// Acquire the profile before reading its aliases. Nonblocking locks mean callers never hold
    /// SQLite's writer lock while they wait for another operation to finish.
    func beginOperation(
        profile: String, origin: String, capability: CapabilityId, revision: String,
        phase: CapabilityPhase, nowMs: UInt64, policy: CapabilityPacing
    ) throws -> CapabilityPermit {
        let scope = try OperationScope(profile: profile, origin: origin)
        guard LearnedWorkflow.isDigest(revision) else {
            throw SiteCapabilityProblem("Use the revision digest of the installed operation.")
        }
        let now = Int64(clamping: nowMs)
        let database = try db()
        let permit = CapabilityPermit(
            owner: self, lockDirectory: databaseURL.deletingLastPathComponent().resolvingSymlinksInPath(),
            scope: scope, capability: capability, revision: revision,
            phase: phase, policy: policy, started: now
        )
        try permit.acquire([scope.primary])
        guard phase != .recover else { return permit }
        try database.transaction {
            permit.heldAliases = try database.operationAliases(scope.primary)
            try permit.acquire(permit.heldAliases)
            try database.reserve(permit.keys, for: permit, at: now)
        }
        return permit
    }

    private func checkOwner(_ permit: CapabilityPermit) throws {
        guard permit.owner === self, !permit.locks.isEmpty else {
            throw SiteCapabilityProblem("This operation has ended or belongs to another store.")
        }
    }

    /// Remember a newly observed account even if another profile is using it. Subsequent calls
    /// can respect the account limit before opening the page or probing the viewer.
    func bindViewer(_ permit: CapabilityPermit, viewer: ViewerSubjectSnapshot, nowMs: UInt64) throws {
        try checkOwner(permit)
        guard !permit.deferred, !permit.stopReserved, permit.phase != .recover else {
            throw SiteCapabilityProblem("Start the operation again before checking the account.")
        }
        let now = max(permit.latest, Int64(clamping: nowMs))
        permit.latest = now
        let aliases = try permit.scope.viewers(viewer)
        guard !aliases.isEmpty else { return }
        let database = try db()
        var verified: Set<String> = []
        let refusal: CapabilityDeferral? = try database.transaction {
            verified = try database.bind(aliases, to: permit.scope, at: now)
            if let prior = permit.verifiedAliases, verified.isDisjoint(with: prior) {
                throw SiteCapabilityProblem("The account changed during this operation. Check the active account.")
            }
            let missing = verified.subtracting(permit.heldAliases)
            do {
                try permit.acquire(missing)
                try database.reserve(missing, for: permit, at: now)
                return nil
            } catch let deferred as CapabilityDeferral {
                return deferred
            }
        }
        if let refusal {
            permit.deferred = true
            throw refusal
        }
        // Hold every acquired lock through cleanup. A changed viewer should not extend the
        // previous account's cooldown or affect its failure streak.
        permit.heldAliases.formUnion(verified)
        permit.verifiedAliases = verified
    }

    func noteProjection(_ check: CapabilityProjection, for permit: CapabilityPermit) throws {
        try checkOwner(permit)
        guard permit.phase == .read, !permit.projections.contains(where: { $0.rung == check.rung }) else {
            throw SiteCapabilityProblem("A read can try each projection once.")
        }
        permit.projections.append(check)
    }

    /// Persist a provider's refusal before a receipt or tab cleanup can be interrupted.
    /// The permit retains its locks. Only finalization records the attempt and its streak.
    func reserveStop(
        _ permit: CapabilityPermit, outcome: CapabilityOutcome, retryAfterMs: UInt64?, nowMs: UInt64
    ) throws {
        try checkOwner(permit)
        guard !permit.deferred, !permit.stopReserved, permit.phase != .recover,
              permit.policy.cooldown(outcome, failures: 1, retryAfterMs: retryAfterMs) > 0 else { return }
        let now = max(permit.latest, Int64(clamping: nowMs))
        let database = try db()
        try database.transaction {
            var limit = try database.operationLimit(permit.keys)
            let wait = permit.policy.cooldown(
                outcome, failures: limit.failures(after: outcome), retryAfterMs: retryAfterMs
            )
            limit.extend(from: now, gap: permit.policy.gap(permit.phase), wait: wait)
            try database.save(limit, for: permit.keys, at: now, preserveFailures: true)
        }
        permit.stopReserved = true
        permit.latest = now
    }

    /// Apply normal spacing from cleanup without restarting a reserved provider wait.
    func finishOperation(
        _ permit: CapabilityPermit, outcome: CapabilityOutcome, degraded: Bool,
        retryAfterMs: UInt64?, nowMs: UInt64
    ) throws {
        try checkOwner(permit)
        defer { permit.locks.removeAll() }
        guard !permit.deferred, permit.phase != .recover else { return }
        // Capture can finish without a receipt. Its deadline must survive a failed sample too.
        try reserveStop(permit, outcome: outcome, retryAfterMs: retryAfterMs, nowMs: nowMs)
        let now = max(permit.latest, Int64(clamping: nowMs))
        let database = try db()
        try database.transaction {
            if permit.policy.enabled {
                var limit = try database.operationLimit(permit.keys)
                limit.failures = limit.failures(after: outcome)
                limit.extend(from: now, gap: permit.policy.gap(permit.phase), wait: 0)
                try database.save(limit, for: permit.keys, at: now)
            }
            try database.sample(permit, outcome: outcome, degraded: degraded, at: now)
        }
    }

    public func operationHealth(profile: String, nowMs: UInt64) throws -> [CapabilityHealth] {
        let profile = try StoreId.normalizeProfile(profile)
        let now = Int64(clamping: nowMs)
        let database = try db()
        return try database.transaction {
            try database.operationHealth(profile: profile, at: now)
        }
    }
}

private extension HistorySQLite {
    static let operationRetentionMs: Int64 = 31 * 86_400_000

    // Only a subject and a handle observed together at one site can join two aliases.
    static let linkedViewers = """
        SELECT peer.viewer FROM linked
        JOIN site_operation_aliases known ON known.viewer=linked.viewer
        JOIN site_operation_aliases peer ON peer.scope=known.scope AND peer.site=known.site
        """

    func operationAliases(_ scope: String, site: String? = nil) throws -> Set<String> {
        // UNION stops cycles. Bound the walk and fail closed before acquiring too many locks.
        let keys = try rows("""
            WITH RECURSIVE linked(viewer) AS (
                SELECT viewer FROM site_operation_aliases WHERE scope=? AND (? IS NULL OR site=?)
                UNION
                \(Self.linkedViewers)
                LIMIT 65
            )
            SELECT DISTINCT viewer FROM linked
            """, [.text(scope), .optional(site), .optional(site)]) { $0.string(0) }
        guard keys.count <= 64, keys.allSatisfy(LearnedWorkflow.isDigest) else {
            throw SiteCapabilityProblem("Vapor Browser could not verify the saved account identifiers.")
        }
        return Set(keys)
    }

    func bind(_ aliases: Set<String>, to scope: OperationScope, at now: Int64) throws -> Set<String> {
        let values: [Value] = [.text(scope.primary), .text(scope.site)]
        var observed = aliases
        if aliases.count == 1 {
            let saved = try rows("""
                SELECT viewer FROM site_operation_aliases WHERE scope=? AND site=? LIMIT 3
                """, values) { $0.string(0) }
            guard saved.count <= 2 else { throw BrowserHistoryError.unsupportedSchema }
            if !aliases.isDisjoint(with: saved) { observed.formUnion(saved) }
        }
        try run("DELETE FROM site_operation_aliases WHERE scope=? AND site=?", values)
        for alias in observed {
            try run("INSERT INTO site_operation_aliases(scope,site,viewer,updated) VALUES(?,?,?,?)",
                    values + [.text(alias), .int(now)])
        }
        return try operationAliases(scope.primary, site: scope.site)
    }

    func operationLimit(_ keys: Set<String>) throws -> OperationLimit {
        var result = OperationLimit()
        for key in keys {
            let entry = try rows("""
                SELECT deadline,cooldown,failures FROM site_operation_limits WHERE scope=?
                """, [.text(key)]) { row in
                    OperationLimit(deadline: row.number(0), cooldown: row.number(1) != 0, failures: row.number(2))
                }.first
            guard let entry else { continue }
            if entry.deadline > result.deadline || entry.deadline == result.deadline && entry.cooldown {
                result.deadline = entry.deadline
                result.cooldown = entry.cooldown
            }
            result.failures = max(result.failures, entry.failures)
        }
        return result
    }

    func reserve(_ keys: Set<String>, for permit: CapabilityPermit, at now: Int64) throws {
        guard permit.policy.enabled else { return }
        let limit = try operationLimit(keys)
        if let refusal = limit.deferral(at: now) { throw refusal }
        let deadline = now + min(Int64.max - now, permit.policy.gap(permit.phase))
        // Before a probe verifies the viewer, retain each account's own failure streak.
        for key in keys {
            try run("""
                INSERT INTO site_operation_limits(scope,deadline,cooldown,failures,updated) VALUES(?,?,0,0,?)
                ON CONFLICT(scope) DO UPDATE SET deadline=excluded.deadline, cooldown=0, updated=excluded.updated
                """, [.text(key), .int(deadline), .int(now)])
        }
    }

    func save(_ limit: OperationLimit, for keys: Set<String>, at now: Int64, preserveFailures: Bool = false) throws {
        for key in keys {
            try run("""
                INSERT INTO site_operation_limits(scope,deadline,cooldown,failures,updated) VALUES(?,?,?,?,?)
                ON CONFLICT(scope) DO UPDATE SET deadline=excluded.deadline, cooldown=excluded.cooldown,
                    failures=CASE WHEN ? THEN failures ELSE excluded.failures END, updated=excluded.updated
                """, [
                    .text(key), .int(limit.deadline), .int(limit.cooldown ? 1 : 0),
                    .int(preserveFailures ? 0 : limit.failures), .int(now), .int(preserveFailures ? 1 : 0),
                ])
        }
    }

    func sample(_ permit: CapabilityPermit, outcome: CapabilityOutcome, degraded: Bool, at now: Int64) throws {
        let group: [Value] = [
            .text(permit.scope.profile), .text(permit.scope.site), .text(permit.capability.rawValue),
            .text(permit.revision), .text(permit.phase.rawValue),
        ]
        let observations = outcome.attemptSucceeded == nil ? [] : permit.projections
        let projections = String(decoding: try JSONEncoder().encode(observations), as: UTF8.self)
        try run("""
            INSERT INTO site_operation_samples(profile,site,capability,revision,phase,outcome,degraded,observed,projections)
                VALUES(?,?,?,?,?,?,?,?,?)
            """, group + [.text(outcome.rawValue), .int(degraded ? 1 : 0), .int(now), .text(projections)])
        // Keep the latest completions in insertion order even when the clock moves backwards.
        let match = "profile=? AND site=? AND capability=? AND revision=? AND phase=?"
        try run("""
            DELETE FROM site_operation_samples WHERE \(match) AND id <= (
                SELECT id FROM site_operation_samples WHERE \(match) ORDER BY id DESC LIMIT 1 OFFSET 100
            )
            """, group + group)
        try run("""
            DELETE FROM site_operation_samples WHERE id <= (
                SELECT id FROM site_operation_samples ORDER BY id DESC LIMIT 1 OFFSET 8192
            )
            """)
        let cutoff = Value.int(now - Self.operationRetentionMs)
        try run("DELETE FROM site_operation_samples WHERE observed < ?", [cutoff])
        // A competing probe may have linked another handle while the active call held only
        // the subject lock. Preserve that link for the full server wait, even after samples expire.
        try run("""
            WITH RECURSIVE linked(viewer) AS (
                SELECT scope FROM site_operation_limits WHERE deadline > ?
                UNION
                \(Self.linkedViewers)
            )
            DELETE FROM site_operation_aliases WHERE updated < ? AND viewer NOT IN (SELECT viewer FROM linked)
            """, [.int(now), cutoff])
        try run("DELETE FROM site_operation_limits WHERE updated < ? AND deadline <= ?", [cutoff, .int(now)])
    }
}

private struct OperationGroup: Hashable {
    let site: String
    let capability: CapabilityId
    let revision: String
    let phase: CapabilityPhase
}

private struct OperationSample {
    let group: OperationGroup
    let outcome: CapabilityOutcome
    let degraded: Bool
    let observed: UInt64
    let projections: [CapabilityProjection]
}

private extension HistorySQLite {
    func operationHealth(profile: String, at now: Int64) throws -> [CapabilityHealth] {
        let samples = try rows("""
            SELECT site,capability,revision,phase,outcome,degraded,observed,projections FROM site_operation_samples
            WHERE profile=? AND observed >= ? ORDER BY id DESC LIMIT 8192
            """, [.text(profile), .int(now - Self.operationRetentionMs)]) { row in
                guard let phase = CapabilityPhase(rawValue: row.string(3)),
                      let outcome = CapabilityOutcome(rawValue: row.string(4)) else {
                    throw BrowserHistoryError.unsupportedSchema
                }
                let group = OperationGroup(
                    site: row.string(0), capability: try CapabilityId(validating: row.string(1)),
                    revision: row.string(2), phase: phase
                )
                return OperationSample(
                    group: group, outcome: outcome, degraded: row.number(5) != 0,
                    observed: UInt64(clamping: row.number(6)),
                    projections: try JSONDecoder().decode([CapabilityProjection].self, from: Data(row.string(7).utf8))
                )
            }
        var groups = Dictionary(grouping: samples, by: \.group)
        var limits: [String: OperationLimit] = [:]
        var results: [CapabilityHealth] = []
        for latest in samples {
            if results.count == CapabilityHealth.reportLimit { break }
            let group = latest.group
            guard let window = groups.removeValue(forKey: group) else { continue }
            if limits[group.site] == nil {
                let scope = OperationScope(normalizedProfile: profile, site: group.site)
                let keys = try operationAliases(scope.primary).union([scope.primary])
                limits[group.site] = try operationLimit(keys)
            }
            let limit = limits[group.site] ?? OperationLimit()
            let deadline = limit.deadline
            let attempts = window.compactMap(\.outcome.attemptSucceeded)
            let successes = attempts.filter { $0 }.count
            var outcomes: [String: Int] = [:]
            var projections = ProjectionHistory()
            for sample in window.reversed() {
                outcomes[sample.outcome.rawValue, default: 0] += 1
                for check in sample.projections { projections.observe(check) }
            }
            results.append(CapabilityHealth(
                profile: profile, site: group.site, capability: group.capability, revision: group.revision,
                phase: group.phase, lastOutcome: latest.outcome, lastAtMs: latest.observed,
                observations: window.count, attempts: attempts.count, successes: successes,
                successRate: attempts.isEmpty ? nil : Double(successes) / Double(attempts.count),
                degraded: window.filter(\.degraded).count, drift: outcomes[CapabilityOutcome.drift.rawValue] ?? 0,
                rejectedProjections: projections.rejected, changedInputs: projections.changed,
                lastSuccessAtMs: window.first { $0.outcome.attemptSucceeded == true }?.observed,
                lastFailureAtMs: window.first { $0.outcome.attemptSucceeded == false }?.observed,
                consecutiveFailures: attempts.prefix(while: { !$0 }).count, outcomes: outcomes,
                nextAllowedAtMs: UInt64(clamping: deadline),
                cooldownUntilMs: limit.cooldown && deadline > now ? UInt64(deadline) : nil,
                retryAfterMs: UInt64(clamping: deadline - now)
            ))
        }
        return results
    }
}
