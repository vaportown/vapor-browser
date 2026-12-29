// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

/// Stops and stalls batch workers between and during inputs. These cases mostly wait, so
/// test-budget-runner.py runs them beside the seeded ledgers.
final class EngramBatchWorkerTests: XCTestCase {
    /// Records each worker the batch host is about to send an input to, and acts on it once.
    private final class WorkerLog: @unchecked Sendable {
        private let lock = NSLock()
        private var pids: [Int32] = []
        private var acted = false
        private var used = 0.0
        func record(_ pid: Int32) { lock.withLock { pids.append(pid) } }
        /// True the first time only.
        func once() -> Bool { lock.withLock { defer { acted = true }; return !acted } }
        /// The processor time, in milliseconds, a worker had used before an input was sent.
        var start: Double { get { lock.withLock { used } } set { lock.withLock { used = newValue } } }
        var workers: [Int32] { lock.withLock { pids.reduce(into: []) { if $0.last != $1 { $0.append($1) } } } }
    }

    private func runBatch(_ inputs: [JSONValue], hook: @escaping @Sendable (Int32, Int, Bool, WorkerLog) -> Void) throws
        -> (results: [Result<JSONValue, EngramSandboxError>], workers: [Int32]) {
        let module = """
        let calls = 0;
        export function transform(input) {
          calls += 1;
          if (input.spin) { while (true) {} }
          let x = 7;
          for (let i = 0; i < input.steps; i += 1) x = (x * 31 + i) % 1000003;
          return [calls, input.n];
        }
        """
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
        // The third input never ends. Its size allows 500 ms of processor time, and the worker
        // is killed before that.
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

    #if canImport(Darwin)
    /// The processor time a worker has used, in milliseconds.
    private static func processorTime(_ pid: Int32) -> Double {
        var usage = rusage_info_v0()
        _ = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) }
        }
        var tick = mach_timebase_info_data_t()
        mach_timebase_info(&tick)
        return Double(usage.ri_user_time + usage.ri_system_time) * Double(tick.numer) / Double(tick.denom) / 1_000_000
    }

    func testTimeWaitingForAProcessorIsNotChargedToAnInput() throws {
        // A busy Mac can hold a worker back while it computes. Stop one that has used 3 ms on an
        // input, for longer than the 200 ms of processor time a small input may use. The whole
        // computation takes far less than that.
        let inputs: [JSONValue] = (0..<3).map { n in
            n == 1 ? .object(["n": .int(1), "steps": .int(100_000)]) : .object(["n": .int(Int64(n))])
        }
        let run = try runBatch(inputs) { pid, position, sent, log in
            guard position == 1 else { return }
            guard sent else {
                log.start = Self.processorTime(pid)
                return
            }
            guard log.once() else { return }
            let giveUp = Date().addingTimeInterval(1)
            while Self.processorTime(pid) < log.start + 3, Date() < giveUp { usleep(200) }
            _ = kill(pid, SIGSTOP)
            usleep(300_000)
            _ = kill(pid, SIGCONT)
        }
        for n in 0..<3 {
            XCTAssertEqual(try run.results[n].get(), .array([.int(1), .int(Int64(n))]), "input \(n)")
        }
        XCTAssertEqual(run.workers.count, 1, "the delayed worker keeps serving the batch")
    }
    #endif
}
