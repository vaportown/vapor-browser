// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

public enum BrowserReadCommand {
    static let name = "browser_read"
    static let tool: McpToolDefinition = {
        let text: JSONValue = .object(["type": .string("string")])
        func fields(_ values: [String: JSONValue]) -> JSONValue {
            .object(["type": .string("object"), "properties": .object(values),
                     "required": .array(values.keys.sorted().map(JSONValue.string)), "additionalProperties": .bool(false)])
        }
        let page = fields(["session": text, "path": text])
        let request = fields(["function": .object(["const": .string(BrowserRead.revision)]), "origin": text, "profile": text,
                              "pages": .object(["type": .string("array"), "items": page, "minItems": .int(1), "maxItems": .int(8)]),
                              "columns": fields(["id": text, "filter": text, "amount": text]), "equals": text])
        return McpToolDefinition(name: name, description: "Read matching IDs and integer amounts from linked, open table pages. Supply a fresh 64-character lowercase hex key for each observation. Reuse it to retrieve the receipt.",
            inputSchema: fields(["key": text, "request": request]))
    }()

    public static func command(_ args: [String: JSONValue]) throws -> DaemonCommand {
        guard Set(args.keys) == ["key", "request"], let key = args["key"]?.stringValue, LearnedWorkflow.isDigest(key),
              let fields = args["request"]?.objectValue, Set(fields.keys) == ["function","profile","origin","pages","columns","equals"],
              let columns = fields["columns"]?.objectValue, Set(columns.keys) == ["id", "filter", "amount"],
              let pages = fields["pages"]?.arrayValue, pages.allSatisfy({ Set($0.objectValue?.keys.map { $0 } ?? []) == ["session","path"] })
        else { throw WorkflowProblem("Supply a receipt key and the table.sum@1 read request.") }
        let request = try JSONDecoder().decode(BrowserRead.self, from: JSONEncoder().encode(fields))
        try request.validate()
        return .browserRead(key: key, request: request, recover: false)
    }
}
