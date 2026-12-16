// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Runs in the initiating CLI or stdio client, never in the shared browser
/// daemon. Vapor authenticates this session and resolves its current task.
public struct SessionPanel {
    public typealias Call = (_ args: [String], _ body: JSONValue?) throws -> JSONValue
    private let task: String?
    private let call: Call

    // spec[impl field.agent.own-session-only]
    public init?(endpoint: URL, environment: [String: String], call: @escaping Call) {
        guard endpoint.port == 7846,
              SessionBrowserClient.headerValue(for: endpoint, environment: environment) != nil,
              environment["VAPOR_SESSION_ID"] != nil,
              Self.credentials.contains(where: {
                  environment[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
              }) else { return nil }
        task = environment["VAPOR_TASK_ID"]
        self.call = call
    }

    // Only the installed Vapor client resolves a wrapper's current access.
    // The link is opaque and is never sent to the browser daemon.
    package static let credentials = ["VAPOR_SESSION_TOKEN", "VAPOR_SESSION_CREDENTIAL", "VAPOR_SESSION_LINK_CREDENTIAL"]

    private func panel() throws -> [String: JSONValue] {
        let result = try call(["panel", "read"], nil)
        guard let fields = result.objectValue, let id = fields["id"]?.stringValue,
              task == nil || task == id, fields["kind"] == .string("session"),
              fields["host_id"]?.stringValue != nil, case .int(let revision) = fields["revision"],
              revision >= 0, fields["tabs"]?.arrayValue != nil else {
            throw WorkflowProblem("Resume the session that opened the page.")
        }
        return fields
    }

    private func subject(_ fields: [String: JSONValue]) -> JSONValue {
        .object(fields.filter { ["host_id", "kind", "id"].contains($0.key) })
    }

    // spec[impl field.agent.tabs]
    private func pin(_ app: String, title: String, target: String, in initial: [String: JSONValue]) -> Bool {
        var fields = initial
        let id = JSONValue.string(app + "-" + target)
        for attempt in 0...1 {
            guard var tabs = fields["tabs"]?.arrayValue else { break }
            if let tab = tabs.first(where: { $0["app"] == .string(app) && $0["target"] == .string(target) }) {
                // Leave a person's choice of title, order, and pin state intact.
                return tab["pinned"] == .bool(true)
            }
            guard tabs.count < 32, !tabs.contains(where: { $0["id"] == id }) else { break }
            tabs.append(.object(["id": id, "title": .string(title), "app": .string(app),
                                 "target": .string(target), "pinned": .bool(true)]))
            fields["tabs"] = .array(tabs)
            fields["focus"] = id
            if let answer = try? call(["panel", "set", "--json-stdin"], .object(fields)) {
                return subject(answer.objectValue ?? [:]) == subject(fields) && answer["tabs"] == .array(tabs)
            }
            // Retry one concurrent edit against a fresh revision of this same panel.
            guard attempt == 0, let fresh = try? panel(), subject(fresh) == subject(initial),
                  fresh["revision"] != initial["revision"] else { break }
            fields = fresh
        }
        return false
    }

    public func pinBrowser(tabId: String) -> Bool {
        guard tabId.hasPrefix("tab_"), (5...64).contains(tabId.utf8.count),
              tabId.utf8.dropFirst(4).allSatisfy({ (48...57).contains($0) }),
              let initial = try? panel() else { return false }
        return pin("browser", title: "Browser", target: tabId, in: initial)
    }

    public static func openedTab(request: Data, reply: Data) -> String? {
        let decoder = JSONDecoder()
        guard let request = try? decoder.decode(McpRequest.self, from: request),
              request.method == "tools/call", request.params?["name"] == .string("browser_open"),
              let id = request.id, let reply = try? decoder.decode(McpResponse.self, from: reply),
              reply.id == id, reply.error == nil, let result = reply.result,
              result["isError"] == nil || result["isError"] == .bool(false) else { return nil }
        return result["structuredContent"]?["panelTabId"]?.stringValue
    }

    // spec[impl library.item.unkept-agent-save]
    public func save(_ article: SessionArticle) throws -> JSONValue {
        let initial = try panel()
        let body = JSONValue.object([
            "subject": subject(initial), "format": .string("article"), "url": .string(article.url),
            "title": .string(article.title), "markdown": .string(article.markdown),
        ])
        let item = try call(["links", "save", "--json-stdin"], body)
        guard let id = item["id"]?.stringValue, id.utf8.count == 32, id.allSatisfy(\.isHexDigit),
              item["kept"] == .bool(false), item["format"] == .string("article"),
              item["markdown"] == .string(article.markdown), let url = item["url"] else {
            throw WorkflowProblem("Check Links before saving this page again.")
        }
        let pinned = pin("links", title: "Links", target: id, in: initial)
        return .object(["id": .string(id), "url": url, "kept": .bool(false), "pinned": .bool(pinned)])
    }
}
