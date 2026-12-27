// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest

@testable import VaporBrowserCore

private actor FaultingHandoffStorage: HandoffStorage {
    enum Operation: Hashable { case begin, update, finish }
    enum Phase { case beforeCommit, afterCommit }
    struct Injected: Error {}

    let db: BrowserHistoryStore
    private var fault: (Operation, Phase)?
    private var attempts: [Operation: [Date]] = [:]

    init(directory: URL) {
        db = BrowserHistoryStore(
            databaseURL: directory.appendingPathComponent("receipts.sqlite"), embedding: { _ in nil })
    }

    func failOnce(_ operation: Operation, _ phase: Phase) { fault = (operation, phase) }
    func times(_ operation: Operation) -> [Date] { attempts[operation] ?? [] }

    private func check(_ operation: Operation, _ phase: Phase) throws {
        if fault?.0 == operation, fault?.1 == phase {
            fault = nil
            throw Injected()
        }
    }

    func handoff(id: String) async throws -> HistoryHandoff? { try await db.handoff(id: id) }

    func beginHandoff(id: String, session: HistorySession, message: String, ownerID: String, at: Date) async throws
        -> HistoryHandoff
    {
        attempts[.begin, default: []].append(at)
        try check(.begin, .beforeCommit)
        let row = try await db.beginHandoff(id: id, session: session, message: message, ownerID: ownerID, at: at)
        try check(.begin, .afterCommit)
        return row
    }

    func updateHandoff(id: String, message: String) async throws -> HistoryHandoff {
        attempts[.update, default: []].append(Date())
        try check(.update, .beforeCommit)
        let row = try await db.updateHandoff(id: id, message: message)
        try check(.update, .afterCommit)
        return row
    }

    func finishHandoff(id: String, status: HistoryHandoffStatus, at: Date) async throws -> HistoryHandoff? {
        attempts[.finish, default: []].append(at)
        try check(.finish, .beforeCommit)
        let row = try await db.finishHandoff(id: id, status: status, at: at)
        try check(.finish, .afterCommit)
        return row
    }
}

@MainActor
final class DurableHandoffReceiptTests: XCTestCase {
    private let session = HistorySession(id: "one-tab", profile: "test", source: .agent, tabID: "tab")
    private var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func receipt(
        _ store: FaultingHandoffStorage, id: String = "first", predecessor: DurableHandoffReceipt? = nil
    ) -> DurableHandoffReceipt {
        DurableHandoffReceipt(
            id: id, session: session, message: "Review order", ownerID: "owner",
            claimed: false, predecessor: predecessor, store: store)
    }

    private func assertInjected(_ task: Task<HistoryHandoff, Error>, file: StaticString = #filePath, line: UInt = #line)
        async
    {
        do {
            _ = try await task.value
            XCTFail("Expected an injected failure", file: file, line: line)
        } catch {
            XCTAssertTrue(error is FaultingHandoffStorage.Injected, "\(error)", file: file, line: line)
        }
    }

    // spec[test telemetry.event.never-content]
    func testOnlyOneStartAndOneOutcomeAcrossPollsMessageChangesAndAmbiguousWrites() async throws {
        for terminal in [HistoryHandoffStatus.done, .cancelled] {
            let dir = directory
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = FaultingHandoffStorage(directory: dir)
            var events = [TelemetryFeature]()
            let request = DurableHandoffReceipt(
                id: "id", session: session, message: "Private instructions", ownerID: "owner",
                claimed: false, store: store, observe: { status in
                    if let event = TelemetryFeature.handoff(status) { events.append(event) }
                })
            try request.prepare(message: "Other instructions", claim: false)
            _ = try await request.flush().value
            request.finish(.needsYou)
            XCTAssertEqual(events, [.handoffStarted])
            await store.failOnce(.finish, .beforeCommit)
            request.finish(terminal)
            request.finish(.cancelled)
            request.finish(.done)
            await assertInjected(request.flush())
            await store.failOnce(.finish, .afterCommit)
            _ = try await request.flush().value
            _ = try await request.flush().value
            XCTAssertEqual(events, [.handoffStarted, terminal == .done ? .handoffDone : .handoffCancelled])
            await store.db.waitForIndex()
        }
        XCTAssertNil(TelemetryFeature.handoff(.interrupted))
    }

    func testRetriesStableBeginAndUpdateAndCoalescesIndependentPolls() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FaultingHandoffStorage(directory: dir)
        let request = receipt(store)

        await store.failOnce(.begin, .beforeCommit)
        let first = request.flush()
        let alsoFirst = request.flush()
        await assertInjected(first)
        await assertInjected(alsoFirst)
        let saved = try await request.flush().value
        let beginTimes = await store.times(.begin)
        XCTAssertEqual(saved.id, "first")
        XCTAssertEqual(beginTimes.count, 2)
        XCTAssertEqual(beginTimes.first, beginTimes.last)
        XCTAssertEqual(
            BrowserHistoryStore.ms(saved.requestedAt), BrowserHistoryStore.ms(try XCTUnwrap(beginTimes.first)))

        XCTAssertThrowsError(try request.prepare(message: "Different task", claim: true))
        try request.prepare(message: "Check the price", claim: false)
        await store.failOnce(.update, .beforeCommit)
        await assertInjected(request.flush())
        try request.prepare(message: nil, claim: true)
        XCTAssertThrowsError(try request.prepare(message: "Another update", claim: false))
        try request.prepare(message: "Check the price", claim: true)

        let pollA = request.flush()
        let pollB = request.flush()
        let values = try await (pollA.value, pollB.value)
        XCTAssertEqual(values.0, values.1)
        XCTAssertEqual(values.0.message, "Check the price")
        let updates = await store.times(.update)
        XCTAssertEqual(updates.count, 2)
        await store.db.waitForIndex()
    }

    func testReadsBackCommittedFailuresAndKeepsFirstCompletion() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FaultingHandoffStorage(directory: dir)
        let request = receipt(store)
        await store.failOnce(.begin, .afterCommit)
        let initial = try await request.flush().value
        XCTAssertEqual(initial.status, .needsYou)
        try request.prepare(message: "Confirm the date", claim: false)
        await store.failOnce(.update, .afterCommit)
        let changed = try await request.flush().value
        XCTAssertEqual(changed.message, "Confirm the date")
        await store.failOnce(.finish, .afterCommit)
        request.finish(.done)
        let completion = request.flush()
        request.finish(.cancelled)
        XCTAssertTrue(request.isTerminal)
        let first = try await completion.value
        let second = try await request.flush().value
        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(first, second)
        XCTAssertThrowsError(try request.prepare(message: "Too late", claim: false))
        for operation in [FaultingHandoffStorage.Operation.begin, .update, .finish] {
            let attempts = await store.times(operation)
            XCTAssertEqual(attempts.count, 1)
        }
        await store.db.waitForIndex()
    }

    func testNewRequestRetriesFailedPredecessorBeforeClaimingSession() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FaultingHandoffStorage(directory: dir)
        let first = receipt(store)
        _ = try await first.flush().value
        first.finish(.cancelled)
        let next = receipt(store, id: "next", predecessor: first)
        await store.failOnce(.finish, .beforeCommit)
        await assertInjected(next.flush())
        let absent = try await store.handoff(id: "next")
        XCTAssertNil(absent)
        let poll = try await next.flush().value
        let old = try await store.handoff(id: "first")
        let completions = await store.times(.finish)
        XCTAssertEqual(completions.count, 2)
        XCTAssertEqual(completions.first, completions.last)
        XCTAssertEqual(old?.status, .cancelled)
        XCTAssertEqual(poll.status, .needsYou)
        XCTAssertEqual(poll.id, "next")
        await store.db.waitForIndex()
    }

    func testNewerGenerationSurvivesAnOlderFailedWrite() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FaultingHandoffStorage(directory: dir)
        let request = receipt(store)
        await store.failOnce(.begin, .beforeCommit)
        let begin = request.flush()
        request.finish(.done)
        let terminal = request.flush()
        await assertInjected(begin)
        let durable = try await terminal.value
        XCTAssertEqual(durable.status, .done)
        let finishTimes = await store.times(.finish)
        XCTAssertEqual(finishTimes.count, 1)
        await store.db.waitForIndex()
    }
}
