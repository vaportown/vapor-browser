// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

@testable import VaporBrowserCore
import XCTest

@MainActor
final class NavigationWaiterTests: XCTestCase {
    private enum Failure: Error { case timedOut, closed, registration }
    private final class Target {}

    private func registered(_ count: Int, in waiters: NavigationWaiters) async throws {
        let limit = ContinuousClock.now + .seconds(2)
        while waiters.count < count {
            guard ContinuousClock.now < limit else { throw Failure.registration }
            await Task.yield()
        }
    }

    func testCompletionReleasesTimeoutCaptureBeforeItsDeadline() async throws {
        let waiters = NavigationWaiters()
        for result: Result<Void, Error> in [.success(()), .failure(Failure.closed), .failure(CancellationError())] {
            weak var retained: Target?
            let task = Task {
                let target = Target()
                retained = target
                try await waiters.wait(timeout: .seconds(20)) { [target] in
                    withExtendedLifetime(target) { Failure.timedOut }
                }
            }
            try await registered(1, in: waiters)
            XCTAssertNotNil(retained)
            waiters.finish(result)
            switch (result, await task.result) {
            case (.success, .success), (.failure(Failure.closed), .failure(Failure.closed)),
                 (.failure(is CancellationError), .failure(is CancellationError)): break
            default: XCTFail("The waiter did not receive its load's result")
            }
            let limit = ContinuousClock.now + .seconds(2)
            while retained != nil, ContinuousClock.now < limit { await Task.yield() }
            XCTAssertNil(retained)
            XCTAssertEqual(waiters.count, 0)
        }
    }

    func testOneDeadlineSettlesAllObservers() async throws {
        let waiters = NavigationWaiters()
        var expirations = 0
        let slow = Task {
            try await waiters.wait(timeout: .seconds(3)) {
                XCTFail("The longer deadline ran")
                return Failure.closed
            }
        }
        try await registered(1, in: waiters)
        let immediate = Task {
            try await waiters.wait(timeout: .zero) {
                expirations += 1
                return Failure.timedOut
            }
        }
        for task in [slow, immediate] {
            do {
                try await task.value
                XCTFail("A timed out navigation reported success")
            } catch Failure.timedOut {}
        }
        XCTAssertEqual(expirations, 1)
        XCTAssertEqual(waiters.count, 0)
    }

    func testSupersededDeadlineCannotFinishTheNextLoad() async throws {
        let waiters = NavigationWaiters()
        weak var retained: Target?
        let previous = Task {
            let target = Target()
            retained = target
            try await waiters.wait(timeout: .seconds(20)) { [target] in
                XCTFail("A superseded deadline ran")
                return withExtendedLifetime(target) { Failure.closed }
            }
        }
        try await registered(1, in: waiters)
        let current = Task {
            waiters.finish(.failure(CancellationError()))
            try await waiters.wait(timeout: .seconds(5)) { Failure.timedOut }
        }
        do {
            try await previous.value
            XCTFail("A replaced navigation reported success")
        } catch is CancellationError {}
        let limit = ContinuousClock.now + .seconds(2)
        while retained != nil, ContinuousClock.now < limit { await Task.yield() }
        XCTAssertNil(retained)
        XCTAssertEqual(waiters.count, 1)
        waiters.finish(.success(()))
        try await current.value
    }
}
