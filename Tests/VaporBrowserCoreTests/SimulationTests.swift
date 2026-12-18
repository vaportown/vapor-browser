// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import XCTest

/// Deterministic SplitMix64 PRNG for seeded deterministic simulation testing (DST).
private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(next() % UInt64(upperBound))
    }
}

/// Remembers a snapshot reference an agent previously observed (may become stale!).
private struct ObservedHandle {
    let tabId: String
    let profile: String
    let epoch: UInt64
    let ref: String
}

final class SimulationTests: XCTestCase {
    private static let profiles = ["default", "work", "claude:hraness", "claude:personal"]
    private static let urls = [
        "https://example.com/",
        "https://example.com/login",
        "https://example.com/dashboard",
        "https://claude.ai/settings/usage",
        "https://github.com/pulls",
    ]

    /// Runs a single deterministic simulation for `seed` over `steps` operations.
    private static func runSimulation(seed: UInt64, steps: Int) -> BrowserSessionLedger {
        var rng = SplitMix64(seed: seed)
        var ledger = BrowserSessionLedger()
        var handles: [ObservedHandle] = []
        var allTabIds: [String] = []
        // Preserve listTabs() order for seeded selection without re-sorting
        // every dictionary on every step. Track the returned records separately.
        var openTabs: [TabRecord] = []

        for step in 0..<steps {
            let countBefore = ledger.trace.count
            var expectedEvents = 1
            let op = rng.nextInt(upperBound: 100)

            if openTabs.isEmpty || op < 20 {
                // Open a new tab in a chosen profile.
                let profile = profiles[rng.nextInt(upperBound: profiles.count)]
                let url = urls[rng.nextInt(upperBound: urls.count)]
                do {
                    let tab = try ledger.openTab(profile: profile, url: url)
                    let slot = openTabs.firstIndex { $0.tabId > tab.tabId } ?? openTabs.count
                    openTabs.insert(tab, at: slot)
                    allTabIds.append(tab.tabId)
                } catch {
                    XCTFail("Seed \(seed) step \(step): unexpected openTab failure: \(error)")
                }
            } else if op < 40 {
                // Navigate an existing open tab (invalidates prior handles).
                let index = rng.nextInt(upperBound: openTabs.count)
                let target = openTabs[index]
                let url = urls[rng.nextInt(upperBound: urls.count)]
                let prevEpoch = target.epoch
                do {
                    let updated = try ledger.navigate(tabId: target.tabId, url: url, expectedProfile: target.profile)
                    openTabs[index] = updated
                    XCTAssertGreaterThan(updated.epoch, prevEpoch, "MonotonicSnapshotEpoch violated on navigate")
                    XCTAssertEqual(updated.profile, target.profile, "ProfileIsolation violated on navigate")
                } catch {
                    XCTFail("Seed \(seed) step \(step): unexpected navigate failure: \(error)")
                }
            } else if op < 62 {
                // Snapshot an existing open tab and record observed handles.
                let index = rng.nextInt(upperBound: openTabs.count)
                let target = openTabs[index]
                let refCount = 1 + rng.nextInt(upperBound: 4)
                let refs = (1...refCount).map { "@e\($0)" }
                let prevEpoch = target.epoch
                do {
                    let updated = try ledger.recordSnapshot(
                        tabId: target.tabId,
                        url: target.url,
                        title: "Title \(step)",
                        refs: refs,
                        expectedProfile: target.profile
                    )
                    openTabs[index] = updated
                    XCTAssertGreaterThan(updated.epoch, prevEpoch, "MonotonicSnapshotEpoch violated on snapshot")
                    for r in refs {
                        handles.append(ObservedHandle(
                            tabId: updated.tabId,
                            profile: updated.profile,
                            epoch: updated.epoch,
                            ref: r
                        ))
                    }
                    // Keep handle buffer bounded while preserving stale handles.
                    if handles.count > 64 {
                        handles.removeFirst(handles.count - 64)
                    }
                } catch {
                    XCTFail("Seed \(seed) step \(step): unexpected snapshot failure: \(error)")
                }
            } else if op < 78 {
                // Attempt action on a previously observed handle (could be fresh, stale epoch, or closed tab).
                if handles.isEmpty {
                    expectedEvents = 0
                } else {
                    let h = handles[rng.nextInt(upperBound: handles.count)]
                    let current = openTabs.first { $0.tabId == h.tabId }
                    let isCurrentlyOpen = current != nil
                    let currentEpoch = current?.epoch
                    let hasRef = current?.knownRefs.contains(h.ref) ?? false

                    do {
                        let acted = try ledger.validateAction(
                            tabId: h.tabId,
                            ref: h.ref,
                            expectedEpoch: h.epoch,
                            expectedProfile: h.profile
                        )
                        // Must ONLY succeed if tab is open, epoch matches, and ref exists.
                        XCTAssertTrue(isCurrentlyOpen, "NoStaleRefAction: succeeded on closed tab")
                        XCTAssertEqual(currentEpoch, h.epoch, "NoStaleRefAction: succeeded on stale epoch")
                        XCTAssertTrue(hasRef, "NoStaleRefAction: succeeded on unknown ref")
                        XCTAssertEqual(acted.profile, h.profile, "ProfileIsolation violated on action")
                    } catch {
                        // Must ONLY fail when tab is closed, epoch is stale, or ref is unknown.
                        XCTAssertFalse(
                            isCurrentlyOpen && currentEpoch == h.epoch && hasRef,
                            "Seed \(seed) step \(step): fresh handle unexpectedly failed: \(error)"
                        )
                    }
                }
            } else if op < 88 {
                // Deliberately test cross-profile isolation rejection & unknown-ref rejection.
                let target = openTabs[rng.nextInt(upperBound: openTabs.count)]
                let wrongProfile = profiles.first { $0 != target.profile } ?? "other"
                XCTAssertThrowsError(
                    try ledger.navigate(tabId: target.tabId, url: urls[0], expectedProfile: wrongProfile)
                ) { err in
                    guard case SessionError.profileMismatch = err else {
                        XCTFail("Expected profileMismatch, got \(err)")
                        return
                    }
                }
                XCTAssertThrowsError(
                    try ledger.validateAction(tabId: target.tabId, ref: "@e999", expectedEpoch: target.epoch)
                )
            } else {
                // Close and rejected action each emit a record. Failed navigation
                // and snapshot calls exit before recording a state change.
                expectedEvents = 2
                let index = rng.nextInt(upperBound: openTabs.count)
                let target = openTabs[index]
                do {
                    _ = try ledger.closeTab(tabId: target.tabId, expectedProfile: target.profile)
                    openTabs.remove(at: index)
                } catch {
                    XCTFail("Seed \(seed) step \(step): unexpected closeTab failure: \(error)")
                }
                XCTAssertNil(ledger.tab(for: target.tabId))
                XCTAssertThrowsError(try ledger.navigate(tabId: target.tabId, url: urls[0]))
                XCTAssertThrowsError(try ledger.recordSnapshot(tabId: target.tabId, url: urls[0], title: "x", refs: ["@e1"]))
                XCTAssertThrowsError(try ledger.validateAction(tabId: target.tabId, ref: "@e1", expectedEpoch: target.epoch))
            }

            XCTAssertEqual(
                ledger.trace.count - countBefore, expectedEvents,
                "Wrong event count for seed \(seed), step \(step), op \(op)"
            )
            XCTAssertEqual(ledger.openTabs.count, openTabs.count)
            // Assert all formal invariants after EVERY step.
            let violations = ledger.checkInvariants()
            XCTAssertTrue(
                violations.isEmpty,
                "Seed \(seed) step \(step): invariant violations: \(violations)"
            )
        }

        XCTAssertEqual(openTabs, ledger.listTabs())
        // Verify all created tabs are accounted for in openTabs ∪ closedTabs.
        XCTAssertEqual(
            Set(allTabIds),
            Set(ledger.openTabs.keys).union(ledger.closedTabs),
            "TabLifecycleConservation: created tabs mismatch"
        )
        return ledger
    }

    func testDeterministicSimulation100SeedsBy150Steps() async throws {
        let seedCount = 100
        let stepsPerSeed = 150
        let totals = await withTaskGroup(
            of: (Int, Int, Int).self,
            returning: (Int, Int, Int).self
        ) { group in
            // XCTest serializes its Swift error hook. Keep independent odd
            // and even seeds together to limit contention on expected throws.
            let lanes = 2
            for lane in 0..<lanes {
                group.addTask {
                    var subtotal = (events: 0, accepted: 0, rejected: 0)
                    for index in stride(from: lane, to: seedCount, by: lanes) {
                        let ledger = Self.runSimulation(seed: UInt64(index + 1), steps: stepsPerSeed)
                        subtotal.events += ledger.trace.count
                        for event in ledger.trace {
                            switch event.kind {
                            case .actionOk: subtotal.accepted += 1
                            case .actionRejectedStale: subtotal.rejected += 1
                            default: break
                            }
                        }
                    }
                    return subtotal
                }
            }
            var totalEvents = 0
            var totalActionOk = 0
            var totalRejectedStale = 0
            for await (events, actionOk, rejectedStale) in group {
                totalEvents += events
                totalActionOk += actionOk
                totalRejectedStale += rejectedStale
            }
            return (totalEvents, totalActionOk, totalRejectedStale)
        }

        // Sanity check that the simulation actually exercised both fresh and stale actions.
        XCTAssertGreaterThan(totals.0, 10_000)
        XCTAssertGreaterThan(totals.1, 100)
        XCTAssertGreaterThan(totals.2, 100)
        XCTAssertEqual([totals.0, totals.1, totals.2], [16_754, 480, 5_133])
    }

    func testSimulationDeterminismAndTraceExport() throws {
        let seed: UInt64 = 42
        let first = Self.runSimulation(seed: seed, steps: 150)
        let second = Self.runSimulation(seed: seed, steps: 150)

        let trace1 = try first.exportTraceJSONL()
        let trace2 = try second.exportTraceJSONL()
        XCTAssertEqual(trace1, trace2, "Same seed must produce byte-identical JSONL trace")
        XCTAssertFalse(trace1.isEmpty)

        // Write trace to a temp file and verify every line decodes back to TraceEvent.
        let traceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vapor-browser-dst-seed-\(seed).jsonl")
        try trace1.write(to: traceURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: traceURL) }

        let readBack = try String(contentsOf: traceURL, encoding: .utf8)
        XCTAssertEqual(readBack, trace1)

        let lines = readBack.split(separator: "\n")
        XCTAssertEqual(lines.count, first.trace.count)
        let decoder = JSONDecoder()
        for line in lines {
            _ = try decoder.decode(TraceEvent.self, from: Data(line.utf8))
        }
    }

    func testSimulationTracesPassSpecValidator() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // VaporBrowserCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // package root
        let validatorURL = packageRoot
            .appendingPathComponent("specs")
            .appendingPathComponent("validate_trace.py")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: validatorURL.path),
            "Expected trace validator at \(validatorURL.path)"
        )

        let seeds: [UInt64] = [1, 7, 42, 99, 2026]
        var traceURLs: [URL] = []
        var expectedCounts: [String] = []
        defer {
            for url in traceURLs {
                try? FileManager.default.removeItem(at: url)
            }
        }
        for seed in seeds {
            let ledger = Self.runSimulation(seed: seed, steps: 150)
            let jsonl = try ledger.exportTraceJSONL()
            let traceURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("vapor-browser-spec-validate-seed-\(seed)-\(UUID().uuidString).jsonl")
            try jsonl.write(to: traceURL, atomically: true, encoding: .utf8)
            traceURLs.append(traceURL)
            // Supply the independent ledger count. A valid JSONL prefix alone
            // cannot reveal a dropped final event.
            expectedCounts += ["--expected-steps", String(ledger.trace.count)]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", validatorURL.path] + expectedCounts + traceURLs.map(\.path)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let stdoutText = String(decoding: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderrText = String(decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

        XCTAssertEqual(
            process.terminationStatus,
            0,
            "validate_trace.py failed for seeds \(seeds) (status \(process.terminationStatus))\nstdout: \(stdoutText)\nstderr: \(stderrText)"
        )
    }
}
