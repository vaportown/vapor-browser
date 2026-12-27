// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

public protocol HandoffStorage: Sendable {
    func handoff(id: String) async throws -> HistoryHandoff?
    func beginHandoff(id: String, session: HistorySession, message: String, ownerID: String, at: Date) async throws
        -> HistoryHandoff
    func updateHandoff(id: String, message: String) async throws -> HistoryHandoff
    func finishHandoff(id: String, status: HistoryHandoffStatus, at: Date) async throws -> HistoryHandoff?
}

extension BrowserHistoryStore: HandoffStorage {}

/// One in-memory intent per visible request. A failed or ambiguous SQLite write never changes its ID or timestamps.
@MainActor
public final class DurableHandoffReceipt {
    public let id: String
    private let session: HistorySession
    private let ownerID: String
    private let store: any HandoffStorage
    private let observe: (HistoryHandoffStatus) -> Void
    private let original: String
    private let requestedAt = Date()
    private var message: String
    private var claimed: Bool
    private var terminal: (status: HistoryHandoffStatus, at: Date)?
    private var predecessor: DurableHandoffReceipt?
    private var began = false
    private var generation: UInt64 = 0
    private var write: (generation: UInt64, task: Task<HistoryHandoff, Error>)?

    public init(
        id: String, session: HistorySession, message: String, ownerID: String, claimed: Bool,
        predecessor: DurableHandoffReceipt? = nil, store: any HandoffStorage = BrowserHistoryStore.shared,
        observe: @escaping (HistoryHandoffStatus) -> Void = { _ in }
    ) {
        self.id = id
        self.session = session
        self.message = message
        self.original = message
        self.ownerID = ownerID
        self.claimed = claimed
        self.predecessor = predecessor
        self.store = store
        self.observe = observe
        // Observe the live request, never a poll, recovery read, or storage retry.
        observe(.needsYou)
    }

    public var isTerminal: Bool { terminal != nil }

    public func prepare(message: String?, claim: Bool) throws {
        guard !isTerminal else { throw BrowserHistoryError.invalidHandoff }
        if let message, message != self.message {
            guard !claimed, !claim else { throw BrowserHistoryError.conflictingRequest }
            guard BrowserHistoryPrivacy.text(message, max: 2048) != nil else {
                throw BrowserHistoryError.invalidHandoff
            }
            self.message = message
            generation += 1
        }
        if claim { claimed = true }
    }

    public func finish(_ status: HistoryHandoffStatus) {
        guard status != .needsYou, terminal == nil else { return }
        terminal = (status, Date())
        generation += 1
        observe(status)
    }

    /// Coalesce polls for the same state. Later generations wait for older writes to settle, including
    /// failures, then reconcile their own desired state against the durable row.
    public func flush() -> Task<HistoryHandoff, Error> {
        if let write, write.generation == generation { return write.task }
        let previous = write?.task
        let version = generation
        let desired = message
        let completion = terminal
        let task = Task {
            _ = await previous?.result
            do {
                if let predecessor {
                    let previousRequest = try await predecessor.flush().value
                    guard previousRequest.status != .needsYou else { throw BrowserHistoryError.conflictingRequest }
                    self.predecessor = nil
                }
                let row = try await reconcile(message: desired, completion: completion)
                if row.status != .needsYou { terminal = (row.status, row.finishedAt ?? row.requestedAt) }
                return row
            } catch {
                if write?.generation == version { write = nil }
                throw error
            }
        }
        write = (version, task)
        return task
    }

    private func reconcile(message: String, completion: (status: HistoryHandoffStatus, at: Date)?) async throws
        -> HistoryHandoff
    {
        guard let normalized = BrowserHistoryPrivacy.text(message, max: 2048) else {
            throw BrowserHistoryError.invalidHandoff
        }
        var row: HistoryHandoff
        if began {
            guard let current = try await store.handoff(id: id), belongs(current) else {
                throw BrowserHistoryError.invalidHandoff
            }
            row = current
        } else {
            let initialMessage = BrowserHistoryPrivacy.text(original, max: 2048)
            row = try await confirmed(
                {
                    try await store.beginHandoff(
                        id: id, session: session, message: original, ownerID: ownerID, at: requestedAt)
                }, afterError: { $0.message == initialMessage })
            began = true
        }
        if row.status == .needsYou, row.message != normalized {
            row = try await confirmed(
                { try await store.updateHandoff(id: id, message: message) },
                afterError: { $0.message == normalized || $0.status != .needsYou })
        }
        if row.status == .needsYou, let completion {
            row = try await confirmed(
                {
                    guard
                        let written = try await store.finishHandoff(
                            id: id, status: completion.status, at: completion.at)
                    else {
                        throw BrowserHistoryError.invalidHandoff
                    }
                    return written
                }, afterError: { $0.status != .needsYou })
        }
        return row
    }

    private func belongs(_ row: HistoryHandoff) -> Bool {
        row.id == id && row.sessionID == session.id && row.profile == session.profile && row.tabID == session.tabID
            && row.ownerID == ownerID && BrowserHistoryStore.ms(row.requestedAt) == BrowserHistoryStore.ms(requestedAt)
    }

    private func confirmed(
        _ write: () async throws -> HistoryHandoff,
        afterError matches: (HistoryHandoff) -> Bool
    ) async throws -> HistoryHandoff {
        do {
            let row = try await write()
            guard belongs(row) else { throw BrowserHistoryError.conflictingRequest }
            return row
        } catch {
            // The write may already have committed before the transport or storage layer reported an error.
            if let current = try? await store.handoff(id: id), belongs(current), matches(current) { return current }
            throw error
        }
    }
}
