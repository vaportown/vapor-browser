// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// Vapor keeps the wrapper ID through an in-place switch. A tab's history ID
/// has a different lifetime and must never be used as a wrapper ID.
public struct BrowserSessionLink: Codable, Equatable, Sendable, Hashable {
    public let sessionId: String?
    public let taskId: String?

    public init(
        sessionId: String? = nil,
        taskId: String? = nil
    ) {
        self.sessionId = sessionId
        self.taskId = taskId
    }

    public var isValid: Bool {
        guard sessionId != nil || taskId != nil else { return false }
        return [sessionId, taskId].compactMap { $0 }.allSatisfy { id in
            (1...256).contains(id.utf8.count) && id.utf8.allSatisfy { (33...126).contains($0) }
        }
    }

    /// The receiver can omit a task for a wrapper launched from a terminal.
    /// Every identifier supplied by the tab must match the current session.
    public func belongs(to current: Self) -> Bool {
        isValid && current.isValid &&
            (sessionId == nil || sessionId == current.sessionId) &&
            (taskId == nil || taskId == current.taskId)
    }
}

public struct SessionBrowserNeed: Codable, Equatable, Sendable {
    public let link: BrowserSessionLink
    public let kind: String
    public let requestId: String
    public let shared: Bool

    public init(
        link: BrowserSessionLink,
        kind: String,
        requestId: String,
        shared: Bool
    ) {
        self.link = link
        self.kind = kind
        self.requestId = requestId
        self.shared = shared
    }

    /// The same opaque handoff identifier travels through both the signed
    /// Mac offer and the session panel. Neither needs the original UUID.
    package static func digest(of request: String) -> String {
        SHA256.hash(data: Data(("vapor.browser.request.v1:" + request).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Resolve only a unique live request. This also works while the tab
    /// is absent from the ordinary tab list during an approved hold.
    package static func focusTarget<Handles: Sequence>(
        in handles: Handles, link: BrowserSessionLink, requestId: String,
        current: (Handles.Element) -> Self?
    ) -> Handles.Element? {
        guard requestId.utf8.count == 64,
              requestId.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        var match: Handles.Element?
        for handle in handles {
            guard let need = current(handle), need.requestId == requestId else { continue }
            guard match == nil, need.link.belongs(to: link) else { return nil }
            match = handle
        }
        return match
    }
}
