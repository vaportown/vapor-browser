// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

/// Stops and stalls batch workers between and during inputs. The pause case waits more than
/// two seconds without using the CPU, so it runs in the catalog process, not the first one.
final class EngramBatchWorkerTests: XCTestCase {
    /// Records each worker the batch host is about to send an input to, and acts on it once.
    private final class WorkerLog: @unchecked Sendable {
        private let lock = NSLock()
        private var pids: [Int32] = []
        private var acted = false
        func record(_ pid: Int32) { lock.withLock { pids.append(pid) } }
        /// True the first time only.
        func once() -> Bool { lock.withLock { defer { acted = true }; return !acted } }
        var workers: [Int32] { lock.withLock { pids.reduce(into: []) { if $0.last != $1 { $0.append($1) } } } }
    }

    private func runBatch(_ inputs: [JSONValue], hook: @escaping @Sendable (Int32, Int, Bool, WorkerLog) -> Void) throws
        -> (results: [Result<JSONValue, EngramSandboxError>], workers: [Int32]) {
        let module = "let calls = 0; export function transform(input) { calls += 1; if (input.spin) { while (true) {} } return [calls, input.n]; }"
        let log = WorkerLog()
        EngramSandbox.batchTestHook = { pid, position, sent in
            log.record(pid)
            hook(pid, position, sent, log)
        }
        defer { EngramSandbox.batchTestHook = nil }
        let results = try EngramSandbox.transform(module: module, inputs: inputs, maxInputBytes: EngramSandbox.maxInputJSONBytes)
        return (results, log.workers)
    }

    func testAWorkerStoppedDuringAnInputChargesThatInputAndANewWorkerGradesTheRest() throws {
        // The third input runs until its 500 ms deadline; the worker is killed during it.
        let padding = String(repeating: "p", count: EngramSandbox.maxJSONBytes)
        let inputs: [JSONValue] = (0..<6).map { n in
            n == 2 ? .object(["n": .int(Int64(n)), "spin": .bool(true), "padding": .string(padding)]) : .object(["n": .int(Int64(n))])
        }
        let run = try runBatch(inputs) { pid, position, sent, log in
            guard position == 2, sent, log.once() else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(20)) { _ = kill(pid, SIGKILL) }
        }
        XCTAssertEqual(run.results[2], .failure(.limitExceeded))
        for n in [0, 1, 3, 4, 5] {
            XCTAssertEqual(try run.results[n].get(), .array([.int(1), .int(Int64(n))]), "input \(n)")
        }
        XCTAssertEqual(run.workers.count, 2, "a new worker grades the inputs after the stopped one")
    }

    func testAnInputTheStoppedWorkerNeverReceivedRunsOnANewWorker() throws {
        let inputs: [JSONValue] = (0..<4).map { .object(["n": .int(Int64($0))]) }
        let run = try runBatch(inputs) { pid, position, sent, log in
            guard position == 1, !sent, log.once() else { return }
            // Stop the idle worker and wait for it to exit before the host sends the input.
            _ = kill(pid, SIGKILL)
            while kill(pid, 0) == 0 { usleep(1_000) }
        }
        for n in 0..<4 {
            XCTAssertEqual(try run.results[n].get(), .array([.int(1), .int(Int64(n))]), "input \(n)")
        }
        XCTAssertEqual(run.workers.count, 2)
    }

    func testAHostPauseBetweenInputsIsNotChargedToTheNextInput() throws {
        // Longer than the two-second bound on one input, which runs only after an input arrives.
        let inputs: [JSONValue] = (0..<3).map { .object(["n": .int(Int64($0))]) }
        let run = try runBatch(inputs) { pid, position, sent, log in
            guard position == 1, !sent, log.once() else { return }
            Thread.sleep(forTimeInterval: 2.3)
        }
        for n in 0..<3 {
            XCTAssertEqual(try run.results[n].get(), .array([.int(1), .int(Int64(n))]), "input \(n)")
        }
        XCTAssertEqual(run.workers.count, 1, "the paused worker keeps serving the batch")
    }
}
