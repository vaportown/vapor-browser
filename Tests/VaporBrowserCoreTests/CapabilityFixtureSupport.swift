// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

/// Each input gets a fresh QuickJS runtime. Inputs for the same module share a worker process,
/// at most eight to a process, as in the catalog grader. Results come back in input order.
func runTransformsConcurrently(_ cases: [(module: String, input: JSONValue)]) throws -> [JSONValue] {
    final class LockedResults: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [JSONValue?]
        private var firstError: Error?

        init(count: Int) {
            self.values = Array(repeating: nil, count: count)
        }

        func store(_ value: JSONValue, at index: Int) {
            lock.lock()
            values[index] = value
            lock.unlock()
        }

        func recordError(_ error: Error) {
            lock.lock()
            if firstError == nil { firstError = error }
            lock.unlock()
        }

        func finish() throws -> [JSONValue] {
            lock.lock()
            defer { lock.unlock() }
            if let firstError { throw firstError }
            return try values.map { try XCTUnwrap($0) }
        }
    }

    var byModule: [String: [Int]] = [:]
    var modules: [String] = []
    for (index, entry) in cases.enumerated() {
        if byModule[entry.module] == nil { modules.append(entry.module) }
        byModule[entry.module, default: []].append(index)
    }
    let batches: [(module: String, indices: [Int])] = modules.flatMap { module in
        let indices = byModule[module]!
        return stride(from: 0, to: indices.count, by: 8).map { (module, Array(indices[$0..<min($0 + 8, indices.count)])) }
    }
    let collector = LockedResults(count: cases.count)
    DispatchQueue.concurrentPerform(iterations: batches.count) { batch in
        let (module, indices) = batches[batch]
        do {
            let outcomes = try EngramSandbox.transform(module: module, inputs: indices.map { cases[$0].input })
            for (index, outcome) in zip(indices, outcomes) {
                collector.store(try outcome.get(), at: index)
            }
        } catch {
            collector.recordError(error)
        }
    }
    return try collector.finish()
}
