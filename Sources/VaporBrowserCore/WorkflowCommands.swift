// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

struct WorkflowArgumentError: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

/// The same explicit tab and string inputs are required over CLI and MCP.
public enum WorkflowCommand: String, CaseIterable, Sendable {
    case teach, capabilities, run

    var toolName: String { "browser_\(rawValue)" }

    private var summary: String {
        switch self {
        case .teach: "Show the selected tab for a human demonstration and save the workflow under a name."
        case .capabilities: "List workflows available for the selected tab’s profile and origin."
        case .run: "Replay a named workflow in the selected tab, using supplied string inputs."
        }
    }

    private var required: [String] { self == .capabilities ? ["tabId"] : ["tabId", "name"] }

    var tool: McpToolDefinition {
        let nonempty: JSONValue = .object(["type": .string("string"), "minLength": .int(1)])
        var properties = Dictionary(uniqueKeysWithValues: required.map { ($0, nonempty) })
        if self == .run {
            properties["inputs"] = .object([
                "type": .string("object"),
                "additionalProperties": .object(["type": .string("string")]),
                "description": .string("Named input values for this run."),
            ])
        }
        return McpToolDefinition(name: toolName, description: summary, inputSchema: .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required.map(JSONValue.string)),
            "additionalProperties": .bool(false),
        ]))
    }

    func command(arguments: [String: JSONValue]) throws -> DaemonCommand {
        let allowed = self == .run ? required + ["inputs"] : required
        guard arguments.keys.allSatisfy(allowed.contains) else {
            throw WorkflowArgumentError(detail: "Unexpected argument to \(toolName). Expected \(allowed.joined(separator: ", ")).")
        }
        func string(_ key: String) throws -> String {
            guard let value = arguments[key]?.stringValue, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WorkflowArgumentError(detail: "Expected a nonempty string for '\(key)'.")
            }
            return value
        }
        let tabId = try string("tabId")
        switch self {
        case .capabilities: return .listWorkflows(tabId: tabId)
        case .teach: return .teachWorkflow(tabId: tabId, name: try string("name"))
        case .run:
            var inputs: [String: String] = [:]
            if let value = arguments["inputs"] {
                guard let object = value.objectValue else {
                    throw WorkflowArgumentError(detail: "'inputs' must be an object with string values.")
                }
                inputs = try object.mapValues {
                    guard let string = $0.stringValue else {
                        throw WorkflowArgumentError(detail: "'inputs' must contain only string values.")
                    }
                    return string
                }
            }
            return .runWorkflow(tabId: tabId, name: try string("name"), inputs: inputs)
        }
    }

    public func parseCLI(_ args: [String]) throws -> DaemonCommand {
        let allowedOptions: Set<String>
        let usage: String
        switch self {
        case .capabilities: (allowedOptions, usage) = (["--url"], "capabilities <tabId>")
        case .teach: (allowedOptions, usage) = (["--url", "--as"], "teach <tabId> --as <name>")
        case .run: (allowedOptions, usage) = (["--url", "--json"], "run <tabId> <name> [--json <object>]")
        }
        let error = WorkflowArgumentError(detail: "Usage: vapor-browser \(usage)")
        var options: [String: String] = [:]
        var positional: [String] = []
        var index = args.startIndex
        while index < args.endIndex {
            let token = args[index]
            index += 1
            guard token.hasPrefix("-") else {
                positional.append(token)
                continue
            }
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0])
            guard allowedOptions.contains(key), options[key] == nil else { throw error }
            if parts.count == 2 {
                options[key] = String(parts[1])
            } else {
                guard index < args.endIndex, !args[index].hasPrefix("--") else { throw error }
                options[key] = args[index]
                index += 1
            }
            guard options[key] != "" else { throw error }
        }
        guard positional.count == (self == .run ? 2 : 1) else { throw error }
        var arguments: [String: JSONValue] = ["tabId": .string(positional[0])]
        switch self {
        case .capabilities: break
        case .teach:
            guard let name = options["--as"] else { throw error }
            arguments["name"] = .string(name)
        case .run:
            arguments["name"] = .string(positional[1])
            if let json = options["--json"] {
                guard let inputs = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else {
                    throw WorkflowArgumentError(detail: "--json must be a JSON object with string values.")
                }
                arguments["inputs"] = inputs
            }
        }
        return try command(arguments: arguments)
    }
}
