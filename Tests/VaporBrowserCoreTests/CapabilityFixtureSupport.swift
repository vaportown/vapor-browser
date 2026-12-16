// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

/// Each input gets a fresh worker. Restore fixture order before asserting on the results.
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

    let collector = LockedResults(count: cases.count)
    DispatchQueue.concurrentPerform(iterations: cases.count) { index in
        let (module, input) = cases[index]
        do {
            collector.store(try EngramSandbox.transform(module: module, input: input), at: index)
        } catch {
            collector.recordError(error)
        }
    }
    return try collector.finish()
}
