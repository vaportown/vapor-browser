// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

/// All callers observing a tab's current load receive the same result.
/// Keep each deadline with its continuation. A sleeping task can otherwise
/// retain an entire data URL after the tab closes or starts a different load.
@MainActor
package final class NavigationWaiters {
    private struct Pending {
        let continuation: CheckedContinuation<Void, Error>
        let deadline: Task<Void, Never>
    }

    private var pending: [Pending] = []
    var count: Int { pending.count }

    package init() {}

    package func wait(timeout: Duration, onTimeout: @escaping @MainActor () -> Error) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let deadline = Task { @MainActor in
                do { try await Task.sleep(for: timeout) } catch { return }
                // The clock may already have fired when the previous load
                // finishes. Never deliver its timeout to a replacement load.
                guard !Task.isCancelled else { return }
                finish(.failure(onTimeout()))
            }
            pending.append(Pending(continuation: continuation, deadline: deadline))
        }
    }

    package func finish(_ result: Result<Void, Error>) {
        let current = pending
        pending = []
        for waiter in current {
            waiter.deadline.cancel()
            waiter.continuation.resume(with: result)
        }
    }
}
