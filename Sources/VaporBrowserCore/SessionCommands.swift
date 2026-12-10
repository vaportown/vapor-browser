// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Both transports require an explicit history scope. An agent profile can never alias the desktop scope.
public enum SessionCommand: String, CaseIterable, Sendable {
    case search = "history_search"
    case request = "request_handoff"
    case status = "handoff_status"

    var toolName: String { "browser_" + rawValue }

    var tool: McpToolDefinition {
        let string: JSONValue = .object(["type": .string("string"), "minLength": .int(1)])
        let properties: [String: JSONValue]
        let required: [String]
        let description: String
        switch self {
        case .search:
            description = "Search local visits by words or meaning. Supply one named agent profile, or desktop: true for human browsing. Results include page metadata and session provenance."
            required = ["query"]
            properties = ["query": string, "profile": string, "desktop": .object(["type": .string("boolean")]),
                          "limit": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(100)]),
                          "offset": .object(["type": .string("integer"), "minimum": .int(0)])]
        case .request:
            description = "Show a named-profile tab with instructions. Returns a request ID for polling until the person returns to the agent or cancels."
            required = ["tabId", "message"]
            properties = ["tabId": string, "message": string]
        case .status:
            description = "Read the durable status of a handoff by request ID: needsYou, done, cancelled or interrupted."
            required = ["id"]
            properties = ["id": string]
        }
        return McpToolDefinition(name: toolName, description: description, inputSchema: .object([
            "type": .string("object"), "properties": .object(properties), "required": .array(required.map(JSONValue.string)),
            "additionalProperties": .bool(false),
        ]))
    }

    public func command(_ args: [String: JSONValue]) throws -> DaemonCommand {
        func error(_ message: String) -> WorkflowArgumentError { WorkflowArgumentError(detail: message) }
        func text(_ key: String, max: Int = 2048) throws -> String {
            guard let value = args[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, value.utf8.count <= max else { throw error("Invalid or missing " + key) }
            return value
        }
        func integer(_ key: String, fallback: Int, range: ClosedRange<Int>) throws -> Int {
            guard let value = args[key] else { return fallback }
            guard case let .int(number) = value, let n = Int(exactly: number), range.contains(n) else {
                throw error("Invalid " + key)
            }
            return n
        }
        let allowed = tool.inputSchema["properties"]?.objectValue ?? [:]
        guard args.keys.allSatisfy({ allowed[$0] != nil }) else { throw error("Unrecognized argument for " + toolName) }
        switch self {
        case .search:
            guard args["desktop"] == nil || args["desktop"]?.boolValue != nil else { throw error("Expected boolean desktop") }
            let desktop = args["desktop"]?.boolValue == true
            let profile = try args["profile"].map { _ in try text("profile", max: 256) }
            guard desktop == (profile == nil) else { throw error("Choose one named profile or desktop browsing.") }
            if let profile { _ = try StoreId.normalizeProfile(profile) }
            return try .searchHistory(query: text("query"), profile: profile, desktop: desktop,
                                      limit: integer("limit", fallback: 30, range: 1...100),
                                      offset: integer("offset", fallback: 0, range: 0...Int.max))
        case .request: return try .requestHandoff(tabId: text("tabId", max: 128), message: text("message"))
        case .status:
            let id = try text("id", max: 64)
            guard UUID(uuidString: id) != nil else { throw error("Expected a handoff request UUID.") }
            return .handoffStatus(id: id)
        }
    }
}

extension SessionCommand {
    public static func parseCLI(group: String, args: [String]) throws -> DaemonCommand {
        let operation: Self
        let usage = WorkflowArgumentError(detail: group == "history"
            ? "Usage: vapor-browser history search <query> (--profile <name> | --desktop) [--limit N] [--offset N]"
            : "Usage: vapor-browser handoff request <tabId> --message <instruction> | handoff status <id>")
        switch (group, args.first) {
        case ("history", "search"): operation = .search
        case ("handoff", "request"): operation = .request
        case ("handoff", "status"): operation = .status
        default: throw usage
        }
        var fields: [String: JSONValue] = [:]
        var positional: [String] = []
        var options = args.dropFirst()
        while let token = options.popFirst() {
            guard token.hasPrefix("--") else { positional.append(token); continue }
            let parts = token.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first else { throw usage }
            let key = String(first)
            guard fields[key] == nil else { throw usage }
            if key == "desktop", parts.count == 1 { fields[key] = .bool(true); continue }
            let value = parts.count == 2 ? String(parts[1]) : options.popFirst()
            guard let value, !value.isEmpty, !value.hasPrefix("--") else { throw usage }
            if key == "url" { continue }
            if key == "limit" || key == "offset" {
                guard let n = Int64(value) else { throw usage }
                fields[key] = .int(n)
            } else { fields[key] = .string(value) }
        }
        guard positional.count == 1 else { throw usage }
        let key = operation == .search ? "query" : (operation == .request ? "tabId" : "id")
        guard fields[key] == nil else { throw usage }
        fields[key] = .string(positional[0])
        return try operation.command(fields)
    }
}
