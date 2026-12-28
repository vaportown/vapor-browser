// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One kernel lock covers every read/modify/write for a workflow, including standalone MCP processes.
/// The cursor counts settled actions in the compiled action list, which may skip demonstrated steps.
public final class WorkflowJournal {
    public enum Status: String, Codable { case running, completed, abandoned }

    public struct Intent: Codable, Equatable {
        public let plan: EngramWritePlan
        public let step: Int
        fileprivate let runID: UUID
        fileprivate let actionIndex: Int
        fileprivate let checkpoint: Data
    }

    public struct Progress: Codable {
        fileprivate let version: Int
        public let id: UUID
        /// Digest of the tab document, scope, revision, inputs, and compiled actions. No raw values are stored.
        public let signature: String
        public let actionCount: Int
        public fileprivate(set) var nextAction: Int
        public fileprivate(set) var status: Status
        public fileprivate(set) var pending: Intent?
    }

    private static let maxBytes = 16 * 1024
    private let directory: Int32
    private let lock: Int32
    private let file = "pending.json"

    public init(directory url: URL) throws {
        let dir = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw WorkflowProblem("Cannot open the workflow directory.") }
        let descriptor = openat(dir, ".run-lock", O_RDWR | O_CREAT | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        do {
            guard descriptor >= 0 else { throw WorkflowProblem("Cannot open the workflow lock.") }
            _ = try Self.privateRegularFile(descriptor)
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw WorkflowProblem("Another run of this workflow is active.") }
        } catch {
            if descriptor >= 0 { close(descriptor) }
            close(dir)
            throw error
        }
        directory = dir
        lock = descriptor
    }

    deinit { close(lock); close(directory) }

    public func progress() throws -> Progress? {
        let descriptor = openat(directory, file, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0 && errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw WorkflowProblem("Cannot read the saved workflow progress.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        let metadata = try Self.privateRegularFile(descriptor)
        guard (1...Int64(Self.maxBytes)).contains(Int64(metadata.st_size)) else { throw Self.invalid() }
        var data = Data()
        while data.count <= Self.maxBytes {
            let part = try handle.read(upToCount: Self.maxBytes + 1 - data.count) ?? Data()
            if part.isEmpty { break }
            data.append(part)
        }
        guard data.count <= Self.maxBytes, let state = try? JSONDecoder().decode(Progress.self, from: data) else { throw Self.invalid() }
        try Self.validate(state)
        return state
    }

    public func pending() throws -> Intent? { try progress()?.pending }

    /// The same workflow can run in many tabs. Only the document that received
    /// the verified actions can resume after them, even at the same address.
    package static func signature(documentID: String, scope: EngramWriteScope, inputs: JSONValue,
                                  actions: [WorkflowAction]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(JSONValue.object([
            "scope": try .fromEncodable(scope), "inputs": inputs, "actions": try .fromEncodable(actions),
            "document": .string(documentID),
        ]))
        return LearnedWorkflow.digest(String(decoding: data, as: UTF8.self))
    }

    /// A finished run stays recognizable across a lost reply. Starting fresh requires a trusted
    /// choice bound to the exact terminal run that was shown to the person.
    @discardableResult
    public func begin(signature: String, actionCount: Int, replacing: UUID? = nil) throws -> Progress {
        guard LearnedWorkflow.isDigest(signature), (1...32).contains(actionCount) else { throw Self.invalid() }
        if let old = try progress() {
            if old.status == .running {
                guard replacing == nil, old.signature == signature, old.actionCount == actionCount else {
                    throw WorkflowProblem("The active workflow belongs to different inputs or a different revision.")
                }
                return old
            }
            guard replacing == old.id else { throw WorkflowProblem("Confirm starting a fresh run of this workflow.") }
        } else if replacing != nil { throw Self.invalid() }
        let state = Progress(version: 1, id: UUID(), signature: signature, actionCount: actionCount,
                             nextAction: 0, status: .running, pending: nil)
        try write(state)
        return state
    }

    public func abandon(runID: UUID) throws {
        guard var current = try progress(), current.id == runID, current.status == .running, current.pending == nil else {
            throw WorkflowProblem("An uncertain action must be reconciled before abandoning the remaining steps.")
        }
        current.status = .abandoned
        try write(current)
    }

    public func record(_ plan: EngramWritePlan, step: Int, actionIndex: Int, ledger: EngramLedger) throws -> Intent {
        guard var state = try progress(), state.status == .running, state.nextAction == actionIndex,
              state.pending == nil, (0..<32).contains(step), ledger.phase(of: plan.id) == .dispatched else {
            throw WorkflowProblem("This action has no approved dispatch at the active workflow cursor.")
        }
        let intent = Intent(plan: plan, step: step, runID: state.id, actionIndex: actionIndex, checkpoint: try ledger.checkpoint())
        state.pending = intent
        try write(state)
        return intent
    }

    public func resolve(_ intent: Intent, scope: EngramWriteScope, evidence: EngramReadback) throws {
        guard var state = try progress(), state.pending == intent else { throw Self.invalid() }
        var ledger = try EngramLedger(restoring: intent.checkpoint)
        try ledger.reconcile(intent.plan, liveScope: scope, evidence: evidence)
        switch ledger.phase(of: intent.plan.id) {
        case .settled: state.nextAction += 1
        case .cancelled: break // Definitively absent. Any new dispatch still requires its own approval.
        default: throw WorkflowProblem("The action still needs an outcome check.")
        }
        state.pending = nil
        if state.nextAction == state.actionCount { state.status = .completed }
        try write(state)
    }

    private static func validate(_ state: Progress) throws {
        guard state.version == 1, LearnedWorkflow.isDigest(state.signature), (1...32).contains(state.actionCount),
              (0...state.actionCount).contains(state.nextAction),
              (state.status == .completed) == (state.nextAction == state.actionCount) else { throw invalid() }
        if let intent = state.pending {
            guard state.status == .running, intent.runID == state.id, intent.actionIndex == state.nextAction,
                  (0..<32).contains(intent.step) else { throw invalid() }
            var ledger = try EngramLedger(restoring: intent.checkpoint)
            guard ledger.phase(of: intent.plan.id) == .indeterminate else { throw invalid() }
            // An ID alone cannot bind the outside scope, revision and request to the approved checkpoint.
            try ledger.reconcile(intent.plan, liveScope: intent.plan.scope, evidence: .unknown)
        }
    }

    private func write(_ state: Progress) throws {
        try Self.validate(state)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)
        guard data.count <= Self.maxBytes else { throw Self.invalid() }
        let temporary = ".run-" + UUID().uuidString
        let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw WorkflowProblem("Cannot save workflow progress.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close(); unlinkat(directory, temporary, 0) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard renameat(directory, temporary, directory, file) == 0, fsync(directory) == 0 else {
            throw WorkflowProblem("Cannot commit workflow progress to disk.")
        }
    }

    private static func privateRegularFile(_ descriptor: Int32) throws -> stat {
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw invalid() }
        return info
    }

    private static func invalid() -> WorkflowProblem { WorkflowProblem("The saved workflow progress is invalid.") }
}
