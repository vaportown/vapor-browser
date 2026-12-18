// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// The identity a trusted host observes before it can use an approval. An adapter revision is
/// the lowercase SHA-256 of its contents. Subject and capability are case-sensitive opaque IDs.
public struct EngramWriteScope: Codable, Equatable, Sendable {
    public let profile: String
    public let origin: String
    public let subject: String
    public let capability: String
    public let revision: String

    public init(profile: String, origin: String, subject: String, capability: String, revision: String) throws {
        guard profile == (try? StoreId.normalizeProfile(profile)),
              let canonicalOrigin = Self.canonicalOrigin(origin),
              Self.isIdentifier(subject), Self.isIdentifier(capability), Self.isDigest(revision)
        else { throw EngramLedgerError.invalidScope }
        self.profile = profile
        self.origin = canonicalOrigin
        self.subject = subject
        self.capability = capability
        self.revision = revision
    }

    private static func canonicalOrigin(_ raw: String) -> String? {
        let normalized = RequestAdmission.normalizeOrigin(raw)
        guard RequestAdmission.invalidOrigins(in: [normalized]).isEmpty,
              let parts = URLComponents(string: normalized),
              let scheme = parts.scheme, let host = parts.host, !host.isEmpty
        else { return nil }
        if let port = parts.port {
            guard (1...65535).contains(port) else { return nil }
            if port != (scheme == "https" ? 443 : 80) { return "\(scheme)://\(host):\(port)" }
        }
        return "\(scheme)://\(host)"
    }

    private static func isIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    fileprivate static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(profile: fields.decode(String.self, forKey: .profile),
                      origin: fields.decode(String.self, forKey: .origin),
                      subject: fields.decode(String.self, forKey: .subject),
                      capability: fields.decode(String.self, forKey: .capability),
                      revision: fields.decode(String.self, forKey: .revision))
    }
}

/// The digest commits to the host's complete canonical request, including target and arguments.
/// Only the host's private journal and native approval UI should receive these plans.
public struct EngramWritePlan: Codable, Equatable, Sendable {
    public let id: UUID
    public let scope: EngramWriteScope
    public let requestDigest: String
    /// Unix time in milliseconds. The approval is invalid at the expiry instant.
    public let expiresAt: UInt64

    public init(id: UUID = UUID(), scope: EngramWriteScope, requestDigest: String, expiresAt: UInt64) {
        self.id = id
        self.scope = scope
        self.requestDigest = requestDigest
        self.expiresAt = expiresAt
    }
}

public enum EngramWritePhase: String, Codable, Sendable {
    case prepared, approved, cancelled, dispatched, indeterminate, settled

    var needsReadback: Bool { self == .dispatched || self == .indeterminate }
}

public enum EngramReadback: Sendable {
    case applied, definitivelyAbsent, unknown
}

public enum EngramLedgerError: Error, Equatable, Sendable {
    case invalidScope, invalidRequestDigest, duplicatePlan, unknownPlan, planMismatch
    case wrongPhase, expired, unresolvedWrite, invalidCheckpoint
}

private struct EngramJournalEntry: Codable, Equatable, Sendable {
    let plan: EngramWritePlan
    var phase: EngramWritePhase
}

/// A single trusted coordinator owns and serializes this state machine. It must durably replace
/// its private checkpoint *before* attempting any claimed external write, and restore the last
/// committed checkpoint after a crash. A missing or unreadable existing journal is an error.
public struct EngramLedger: Sendable {
    private var entries: [UUID: EngramJournalEntry] = [:]

    public init() {}

    public func phase(of id: UUID) -> EngramWritePhase? { entries[id]?.phase }

    public mutating func prepare(_ plan: EngramWritePlan, now: UInt64) throws {
        guard entries[plan.id] == nil else { throw EngramLedgerError.duplicatePlan }
        guard EngramWriteScope.isDigest(plan.requestDigest) else { throw EngramLedgerError.invalidRequestDigest }
        guard now < plan.expiresAt else { throw EngramLedgerError.expired }
        entries[plan.id] = EngramJournalEntry(plan: plan, phase: .prepared)
    }

    /// The host calls this only after the owner approves this exact plan in trusted UI.
    public mutating func approve(_ plan: EngramWritePlan, now: UInt64) throws {
        let entry = try entry(for: plan.id)
        guard entry.phase == .prepared else { throw EngramLedgerError.wrongPhase }
        guard entry.plan == plan else { throw EngramLedgerError.planMismatch }
        guard now < plan.expiresAt else { throw EngramLedgerError.expired }
        entries[plan.id]?.phase = .approved
    }

    /// Supply the live observed scope and the digest of the request about to be dispatched.
    /// A second profile or adapter revision cannot bypass another unsettled write for this
    /// origin, subject and capability.
    public mutating func beginDispatch(id: UUID, liveScope: EngramWriteScope, requestDigest: String, now: UInt64) throws {
        let entry = try entry(for: id)
        guard entry.phase == .approved else { throw EngramLedgerError.wrongPhase }
        guard entry.plan.scope == liveScope, entry.plan.requestDigest == requestDigest
        else { throw EngramLedgerError.planMismatch }
        guard now < entry.plan.expiresAt else { throw EngramLedgerError.expired }
        guard !hasUnresolvedWrite(in: liveScope) else { throw EngramLedgerError.unresolvedWrite }
        entries[id]?.phase = .dispatched
    }

    public mutating func cancel(id: UUID) throws {
        let entry = try entry(for: id)
        guard entry.phase == .prepared || entry.phase == .approved else { throw EngramLedgerError.wrongPhase }
        entries[id]?.phase = .cancelled
    }

    /// An independent observation for the exact plan is required to release its fence.
    /// A timeout or an inconclusive response leaves the plan indeterminate.
    public mutating func reconcile(_ plan: EngramWritePlan, liveScope: EngramWriteScope, evidence: EngramReadback) throws {
        let entry = try entry(for: plan.id)
        guard entry.phase.needsReadback else { throw EngramLedgerError.wrongPhase }
        guard entry.plan == plan, entry.plan.scope == liveScope else { throw EngramLedgerError.planMismatch }
        switch evidence {
        case .applied: entries[plan.id]?.phase = .settled
        case .definitivelyAbsent: entries[plan.id]?.phase = .cancelled
        case .unknown: entries[plan.id]?.phase = .indeterminate
        }
    }

    private func entry(for id: UUID) throws -> EngramJournalEntry {
        guard let entry = entries[id] else { throw EngramLedgerError.unknownPlan }
        return entry
    }

    private struct Fence: Hashable {
        let origin: String
        let subject: String
        let capability: String

        init(_ scope: EngramWriteScope) {
            origin = scope.origin
            subject = scope.subject
            capability = scope.capability
        }
    }

    func hasUnresolvedWrite(in scope: EngramWriteScope) -> Bool {
        let fence = Fence(scope)
        return entries.values.contains { $0.phase.needsReadback && Fence($0.plan.scope) == fence }
    }

    private struct Checkpoint: Codable {
        let version: Int
        let entries: [EngramJournalEntry]
    }

    public func checkpoint() throws -> Data {
        // Canonical UUID text sorts in byte order. Avoid formatting both IDs on every comparison.
        let ordered = entries.values.sorted { $0.plan.id < $1.plan.id }
        return try JSONEncoder().encode(Checkpoint(version: 1, entries: ordered))
    }

    /// Accept only a trusted private checkpoint from the coordinator. An approved plan needs
    /// fresh owner approval after restart. A dispatch without a readback remains fenced.
    public init(restoring data: Data) throws {
        let checkpoint = try JSONDecoder().decode(Checkpoint.self, from: data)
        guard checkpoint.version == 1 else { throw EngramLedgerError.invalidCheckpoint }
        var fences: Set<Fence> = []
        for var entry in checkpoint.entries {
            let plan = entry.plan
            guard entries[plan.id] == nil, EngramWriteScope.isDigest(plan.requestDigest),
                  plan.expiresAt != 0 else { throw EngramLedgerError.invalidCheckpoint }
            if entry.phase.needsReadback {
                guard fences.insert(Fence(plan.scope)).inserted else { throw EngramLedgerError.invalidCheckpoint }
                entry.phase = .indeterminate
            } else if entry.phase == .approved {
                entry.phase = .prepared
            }
            entries[plan.id] = entry
        }
    }
}
