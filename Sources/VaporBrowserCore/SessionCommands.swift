// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Both transports require an explicit history scope. An agent profile can never alias the desktop scope.
public enum SessionCommand: String, CaseIterable, Sendable {
    case profiles, sessions
    case profileIcon = "profile_icon"
    case search = "history_search"
    case request = "request_handoff"
    case status = "handoff_status"
    case pick
    case context

    var toolName: String { "browser_" + rawValue }

    var tool: McpToolDefinition {
        let string: JSONValue = .object(["type": .string("string"), "minLength": .int(1)])
        let properties: [String: JSONValue]
        let required: [String]
        let description: String
        switch self {
        case .profiles:
            description = "List named profiles and their open tab counts. Check the intended profile before opening a signed-in tab."
            required = []
            properties = [:]
        case .profileIcon:
            description = "Leave new site profiles on auto for local favicons and bundled logos. Choose a symbol from browser_profiles or restore auto. Only use favicon:example.com when the person asks to send that domain to Google."
            required = ["profile", "icon"]
            properties = ["profile": string, "icon": string]
        case .sessions:
            description = "List recent agent sessions in one profile. Supply a session ID to read its visits, newest first."
            required = ["profile"]
            properties = ["profile": string, "session": string,
                          "limit": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(100)]),
                          "offset": .object(["type": .string("integer"), "minimum": .int(0)])]
        case .pick:
            description = "Ask the person to point to an element on this Mac. Wait for a reviewed selector or cancellation. Selection does not authorize a click."
            required = ["tabId", "message"]
            properties = ["tabId": string, "message": string]
        case .context:
            description = "List tabs linked to this Vapor session or resolve the document or selection ID from a prompt. Confirm the page before acting."
            required = []
            properties = ["id": string]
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
        case .profiles: return .profiles
        case .profileIcon:
            let profile = try text("profile", max: 128)
            _ = try StoreId.normalizeProfile(profile)
            return try .profileIcon(profile: profile, icon: text("icon", max: 261))
        case .sessions:
            let profile = try text("profile", max: 256)
            _ = try StoreId.normalizeProfile(profile)
            let id = try args["session"].map { _ in try text("session", max: 36) }
            if let id, UUID(uuidString: id) == nil { throw error("Expected a Browser session ID.") }
            return try .sessions(profile: profile, session: id, limit: integer("limit", fallback: 30, range: 1...100),
                                 offset: integer("offset", fallback: 0, range: 0...Int.max))
        case .search:
            guard args["desktop"] == nil || args["desktop"]?.boolValue != nil else { throw error("Expected boolean desktop") }
            let desktop = args["desktop"]?.boolValue == true
            let profile = try args["profile"].map { _ in try text("profile", max: 256) }
            guard desktop == (profile == nil) else { throw error("Choose one named profile or desktop browsing.") }
            if let profile { _ = try StoreId.normalizeProfile(profile) }
            return try .searchHistory(query: text("query"), profile: profile, desktop: desktop,
                                      limit: integer("limit", fallback: 30, range: 1...100),
                                      offset: integer("offset", fallback: 0, range: 0...Int.max))
        case .pick: return try .pickElement(tabId: text("tabId", max: 128), message: text("message"))
        case .context:
            let id = try args["id"].map { _ in try text("id", max: 36) }
            if let id, UUID(uuidString: id) == nil { throw error("Expected a Browser context ID.") }
            return .sessionContext(id: id)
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
        let help = switch group {
        case "profile-icon": "Usage: vapor-browser profile-icon <profile> <name|auto|favicon:example.com>"
        case "pick": "Usage: vapor-browser pick <tabId> --message <question>"
        case "context": "Usage: vapor-browser context [id]"
        case "history" where args.first == "sessions": "Usage: vapor-browser history sessions --profile <name> [--session <id>] [--limit N] [--offset N]"
        case "history": "Usage: vapor-browser history search <query> (--profile <name> | --desktop) [--limit N] [--offset N]"
        default: "Usage: vapor-browser handoff request <tabId> --message <instruction> | handoff status <id>"
        }
        let usage = WorkflowArgumentError(detail: help)
        switch (group, args.first) {
        case ("history", "sessions"): operation = .sessions
        case ("history", "search"): operation = .search
        case ("handoff", "request"): operation = .request
        case ("handoff", "status"): operation = .status
        case ("profile-icon", _): operation = .profileIcon
        case ("pick", _): operation = .pick
        case ("context", _): operation = .context
        default: throw usage
        }
        var fields: [String: JSONValue] = [:]
        var positional: [String] = []
        var options = args.dropFirst([.pick, .context, .profileIcon].contains(operation) ? 0 : 1)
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
        if operation == .profileIcon {
            guard positional.count == 2, fields.isEmpty else { throw usage }
            return try operation.command(["profile": .string(positional[0]), "icon": .string(positional[1])])
        }
        if operation == .sessions, positional.isEmpty { return try operation.command(fields) }
        if operation == .context, positional.isEmpty && fields.isEmpty { return .sessionContext(id: nil) }
        guard positional.count == 1 else { throw usage }
        let key = operation == .search ? "query" : (operation == .request || operation == .pick ? "tabId" : "id")
        guard fields[key] == nil else { throw usage }
        fields[key] = .string(positional[0])
        return try operation.command(fields)
    }
}
