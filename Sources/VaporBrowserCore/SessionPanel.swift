// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Runs in the initiating CLI or stdio client, never in the shared browser
/// daemon. Vapor authenticates this session and resolves its current task.
public struct SessionPanel {
    public typealias Call = (_ args: [String], _ body: JSONValue?) throws -> JSONValue
    private let session: String
    private let task: String?
    private let call: Call

    // spec[impl field.agent.own-session-only]
    public init?(endpoint: URL, environment: [String: String], call: @escaping Call) {
        guard endpoint.port == 7846,
              SessionBrowserClient.headerValue(for: endpoint, environment: environment) != nil,
              let session = environment["VAPOR_SESSION_ID"],
              Self.credentials.contains(where: {
                  environment[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
              }) else { return nil }
        self.session = session
        task = environment["VAPOR_TASK_ID"]
        self.call = call
    }

    // Only the installed Vapor client resolves a wrapper's current access.
    // The link is opaque and is never sent to the browser daemon.
    package static let credentials = ["VAPOR_SESSION_TOKEN", "VAPOR_SESSION_CREDENTIAL", "VAPOR_SESSION_LINK_CREDENTIAL"]

    // Only an installed client without panel context may use the old read path.
    // Refuse an expired pass, a malformed response, or a denied command.
    package struct MissingContextCommand: Error {
        package init() {}
    }

    private static let panelUsage = "vapor panel read [--json-stdin] | set --json-stdin "

    private static func advertises(_ command: String, in help: String) -> Bool {
        help.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix(command) }
    }

    package static func lacksContextCommand(_ help: Data) -> Bool {
        guard let text = String(data: help, encoding: .utf8) else { return false }
        return advertises(panelUsage, in: text) && !text.contains("vapor panel context")
    }

    // spec[impl view.browser.pin]
    // The Rex screen supports handoffs without a panel. Only probe a local session,
    // and never infer support or a reason to retry from a refused write.
    package static func installed(endpoint: URL, environment: [String: String], saving: Bool,
                                  run: @escaping ([String], JSONValue?) throws -> Data) -> Self? {
        let client = Self(endpoint: endpoint, environment: environment) { args, body in
            let response: Data
            do { response = try run(args, body) }
            catch {
                if args == ["panel", "context"], let help = try? run(["--help"], nil),
                   lacksContextCommand(help) { throw MissingContextCommand() }
                throw error
            }
            return try JSONDecoder().decode(JSONValue.self, from: response)
        }
        guard let client, let data = try? run(["--help"], nil), let help = String(data: data, encoding: .utf8),
              advertises(panelUsage, in: help),
              !saving || advertises("vapor links save|", in: help) else { return nil }
        return client
    }

    private func panel() throws -> [String: JSONValue] {
        try validatePanel(call(["panel", "read"], nil))
    }

    private func validatePanel(_ result: JSONValue) throws -> [String: JSONValue] {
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

    // Match the host's panel Subject grammar. These identifiers are opaque.
    private static func reference(_ field: JSONValue?) -> String? {
        guard let id = field?.stringValue, (1...256).contains(id.utf8.count), id != ".", id != "..",
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || "-_.:".utf8.contains($0) }) else { return nil }
        return id
    }

    // spec[impl view.browser.pin] spec[ref field.agent.own-session-only]
    private func browserPanel(_ reply: JSONValue, matching expected: JSONValue? = nil) throws -> [String: JSONValue] {
        let failure = WorkflowProblem("Resume the session that opened the page.")
        guard reply["session_id"] == .string(session), let panel = reply["panel"] else { throw failure }
        let pass = try validatePanel(panel)
        guard let mission = reply["mission_panel"] else {
            guard expected == nil || expected == subject(pass) else { throw failure }
            return pass
        }
        // The host only issues a Mission subject for a live pass. Each explicit
        // read and edit rechecks that claim against the same session credential.
        guard Self.reference(pass["id"]) == session, let host = Self.reference(pass["host_id"]),
              Self.reference(mission["host_id"]) == host,
              let id = Self.reference(mission["id"]), id != session,
              mission == .object(["kind": .string("mission"), "host_id": .string(host), "id": .string(id)]),
              expected == nil || expected == mission else { throw failure }
        let current = try call(["panel", "read", "--json-stdin"], mission)
        guard let fields = current.objectValue, subject(fields) == mission,
              Self.reference(fields["host_id"]) == host, Self.reference(fields["id"]) == id,
              case .int(let revision) = fields["revision"], revision >= 0, revision < Int64.max,
              let tabs = fields["tabs"]?.arrayValue, tabs.count <= 32,
              fields.keys.allSatisfy({ ["host_id", "kind", "id", "revision", "tabs", "focus"].contains($0) })
        else { throw failure }
        return fields
    }

    // spec[impl field.agent.tabs+2]
    private func pin(_ app: String, title: String, target: String, in initial: [String: JSONValue],
                     usingContext: Bool = false) -> Bool {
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
                if fields["kind"] == .string("mission") {
                    guard Self.reference(answer["host_id"]) != nil, Self.reference(answer["id"]) != nil,
                          answer["focus"] == id, case .int(let revision) = fields["revision"],
                          answer["revision"] == .int(revision + 1) else { return false }
                }
                return subject(answer.objectValue ?? [:]) == subject(fields) && answer["tabs"] == .array(tabs)
            }
            // Retry one concurrent edit against a fresh revision of this same panel.
            guard attempt == 0 else { break }
            let fresh = try? usingContext
                ? browserPanel(call(["panel", "context"], nil), matching: subject(initial))
                : panel()
            guard let fresh, subject(fresh) == subject(initial),
                  case .int(let old) = initial["revision"], case .int(let updated) = fresh["revision"],
                  updated > old else { break }
            fields = fresh
        }
        return false
    }

    public func pinBrowser(tabId: String) -> Bool {
        pinBrowser(tabId: tabId, historySessionID: nil, databaseURL: BrowserHistoryStore.defaultDatabaseURL)
    }

    // spec[impl field.agent.own-session-only]
    package func pinBrowser(tabId: String, historySessionID: String?, databaseURL: URL) -> Bool {
        guard tabId.hasPrefix("tab_"), (5...64).contains(tabId.utf8.count),
              tabId.utf8.dropFirst(4).allSatisfy({ (48...57).contains($0) }) else { return false }
        let reply: JSONValue
        do {
            reply = try call(["panel", "context"], nil)
        } catch is MissingContextCommand {
            guard let fields = try? panel() else { return false }
            return pin("browser", title: "Browser", target: tabId, in: fields)
        } catch { return false }
        guard let initial = try? browserPanel(reply) else { return false }
        if let historySessionID, UUID(uuidString: historySessionID) != nil,
           let context = HistorySessionContext(sessionID: session, project: reply["project"]?.stringValue,
                                               title: reply["title"]?.stringValue) {
            try? context.attach(to: databaseURL, sessionID: historySessionID, tabID: tabId)
        }
        return pin("browser", title: "Browser", target: tabId, in: initial, usingContext: true)
    }

    package static func historyID(_ id: String?, address: String?) -> String? {
        guard let address, let url = URL(string: address), BrowserHistoryPrivacy.location(url) != nil else { return nil }
        return id
    }

    public static func openedTab(request: Data, reply: Data) -> String? {
        openedPage(request: request, reply: reply)?.tabID
    }

    package static func openedPage(request: Data, reply: Data) -> (tabID: String, historySessionID: String?)? {
        let decoder = JSONDecoder()
        guard let request = try? decoder.decode(McpRequest.self, from: request),
              request.method == "tools/call", request.params?["name"] == .string("browser_open"),
              let id = request.id, let reply = try? decoder.decode(McpResponse.self, from: reply),
              reply.id == id, reply.error == nil, let result = reply.result,
              result["isError"] == nil || result["isError"] == .bool(false) else { return nil }
        guard let fields = result["structuredContent"], let id = fields["panelTabId"]?.stringValue else { return nil }
        return (id, fields["historySessionId"]?.stringValue)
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
