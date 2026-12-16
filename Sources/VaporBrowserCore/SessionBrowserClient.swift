// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Session metadata describes the work that opened a tab. It grants no
/// access to a profile. Only a native client of the local daemon can use it.
public struct SessionBrowserClient: Equatable, Sendable {
    public static let header = "X-Vapor-Session"
    public let link: BrowserSessionLink?

    public init?(loopback: Bool, headers: [String: String]) {
        guard loopback, headers["origin"] == nil, headers["sec-fetch-site"] == nil else { return nil }
        guard let raw = headers[Self.header.lowercased()] else {
            self.link = nil
            return
        }
        guard raw.utf8.count <= 1536, let data = Data(base64Encoded: raw),
              let value = try? JSONDecoder().decode(BrowserSessionLink.self, from: data),
              value.isValid else { return nil }
        link = value
    }

    public static func headerValue(for url: URL, environment: [String: String]) -> String? {
        guard url.scheme == "http", let host = url.host?.lowercased(),
              ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              ["/rpc", "/mcp"].contains(url.path) else { return nil }
        let value = BrowserSessionLink(sessionId: environment["VAPOR_SESSION_ID"], taskId: environment["VAPOR_TASK_ID"])
        guard value.isValid else { return nil }
        return (try? JSONEncoder().encode(value))?.base64EncodedString()
    }
}

public enum SessionTabAction: String, Codable, Sendable {
    case focus, preview, point
}

/// Only a reviewed selection can produce an element. Cancellation has no
/// selector and cannot be mistaken for permission to act.
public struct BrowserPickResult: Codable, Equatable, Sendable {
    public let status: String
    public let tabId: String
    public let selection: SessionBrowserSelection?

    public init(tabId: String, selection: SessionBrowserSelection?) {
        self.status = selection == nil ? "cancelled" : "selected"
        self.tabId = tabId
        self.selection = selection
    }
}

public protocol SessionBrowserEngine: BrowserEngine {
    func focusSessionRequest(link: BrowserSessionLink, requestId: String) async throws
    func sessionTabs() async -> [SessionBrowserTab]
    func sessionNeeds() async -> [SessionBrowserNeed]
    func openSessionTab(link: BrowserSessionLink) async throws -> SessionBrowserTab
    func sessionTabAction(tabId: String, documentId: String, link: BrowserSessionLink,
                          action: SessionTabAction, requestId: String?) async throws -> SessionBrowserResult
    func pickElement(tabId: String, message: String, link: BrowserSessionLink?) async throws -> BrowserPickResult
    func sessionContext(link: BrowserSessionLink, id: String?) async throws -> [SessionBrowserTab]
    func article(link: BrowserSessionLink, documentId: String) async throws -> SessionArticle
}

extension McpDispatcher {
    /// Session-aware clients can request their own context and picks. The
    /// host list and operations on another session belong to the native app.
    func companionEngine() throws -> any SessionBrowserEngine {
        guard sessionClient?.link == nil else {
            throw WorkflowProblem("Use vapor-browser context for this session.")
        }
        return try localSessionEngine()
    }

    func localSessionEngine() throws -> any SessionBrowserEngine {
        guard sessionClient != nil, let local = engine as? any SessionBrowserEngine else {
            throw WorkflowProblem("Connect to Vapor Browser on this Mac.")
        }
        return local
    }
}
