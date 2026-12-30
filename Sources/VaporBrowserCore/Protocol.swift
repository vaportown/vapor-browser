// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

// MARK: - Sendable JSON Value

/// A strongly-typed, Swift 6 `Sendable` representation of arbitrary JSON values.
public enum JSONValue: Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int64(exactly: d)
        default: return nil
        }
    }

    public var uint64Value: UInt64? {
        guard let i = intValue, i >= 0 else { return nil }
        return UInt64(i)
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let dict) = self {
            return dict[key]
        }
        return nil
    }

    /// Encodes any `Encodable` value into a `JSONValue`.
    public static func fromEncodable<T: Encodable>(_ value: T, dateEncoding: JSONEncoder.DateEncodingStrategy = .deferredToDate) throws -> JSONValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = dateEncoding
        let data = try encoder.encode(value)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try Self.decodeArray(from: decoder, container: container) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let b):
            try container.encode(b)
        case .int(let i):
            try container.encode(i)
        case .double(let d):
            try container.encode(d)
        case .string(let s):
            try container.encode(s)
        case .array(let a):
            try container.encode(a)
        case .object(let o):
            try container.encode(o)
        }
    }
}

// MARK: - MCP JSON-RPC 2.0 Wire Types

/// JSON-RPC 2.0 request/response identifier (string or integer).
public enum JSONRPCId: Equatable, Hashable, Sendable, Codable {
    case int(Int64)
    case string(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else {
            throw DecodingError.typeMismatch(
                JSONRPCId.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "JSON-RPC id must be an integer or string"
                )
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let i):
            try container.encode(i)
        case .string(let s):
            try container.encode(s)
        }
    }
}

public struct McpRequest: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: JSONRPCId?
    public let method: String
    public let params: JSONValue?

    public init(
        jsonrpc: String = "2.0",
        id: JSONRPCId? = nil,
        method: String,
        params: JSONValue? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct McpError: Codable, Equatable, Sendable {
    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603

    public let code: Int
    public let message: String
    public let data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

public struct McpResponse: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: JSONRPCId?
    public let result: JSONValue?
    public let error: McpError?

    public init(
        jsonrpc: String = "2.0",
        id: JSONRPCId?,
        result: JSONValue? = nil,
        error: McpError? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.result = result
        self.error = error
    }

    public static func success(id: JSONRPCId?, result: JSONValue) -> McpResponse {
        McpResponse(id: id, result: result, error: nil)
    }

    public static func failure(id: JSONRPCId?, error: McpError) -> McpResponse {
        McpResponse(id: id, result: nil, error: error)
    }

    private enum CodingKeys: String, CodingKey {
        case jsonrpc, id, result, error
    }

    /// A JSON-RPC 2.0 response always carries `id`; it is `null` when the request's id could not be
    /// read (a parse error or an invalid request).
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(jsonrpc, forKey: .jsonrpc)
        if let id {
            try container.encode(id, forKey: .id)
        } else {
            try container.encodeNil(forKey: .id)
        }
        try container.encodeIfPresent(result, forKey: .result)
        try container.encodeIfPresent(error, forKey: .error)
    }
}

public struct McpToolDefinition: Codable, Equatable, Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

public struct McpContentBlock: Codable, Equatable, Sendable {
    public let type: String
    public let text: String?
    public let data: String?
    public let mimeType: String?

    public init(type: String, text: String? = nil, data: String? = nil, mimeType: String? = nil) {
        self.type = type
        self.text = text
        self.data = data
        self.mimeType = mimeType
    }

    public static func text(_ text: String) -> McpContentBlock {
        McpContentBlock(type: "text", text: text)
    }

    public static func image(base64Data: String, mimeType: String = "image/png") -> McpContentBlock {
        McpContentBlock(type: "image", data: base64Data, mimeType: mimeType)
    }
}

public struct McpCallToolResult: Codable, Equatable, Sendable {
    public let content: [McpContentBlock]
    public let isError: Bool?
    public let structuredContent: [String: JSONValue]?

    public init(content: [McpContentBlock], isError: Bool? = nil, structuredContent: [String: JSONValue]? = nil) {
        self.content = content
        self.isError = isError
        self.structuredContent = structuredContent
    }

    public static func text(_ text: String, isError: Bool = false) -> McpCallToolResult {
        McpCallToolResult(content: [.text(text)], isError: isError ? true : nil)
    }

    // The response encoder writes these strings once, including large
    // screenshots. Avoid re-encoding and parsing every content block first.
    package var json: JSONValue {
        let blocks: [JSONValue] = content.map { block in
            var fields: [String: JSONValue] = ["type": .string(block.type)]
            if let text = block.text { fields["text"] = .string(text) }
            if let data = block.data { fields["data"] = .string(data) }
            if let type = block.mimeType { fields["mimeType"] = .string(type) }
            return .object(fields)
        }
        var result: [String: JSONValue] = ["content": .array(blocks)]
        if let isError { result["isError"] = .bool(isError) }
        if let structuredContent { result["structuredContent"] = .object(structuredContent) }
        return .object(result)
    }
}

// MARK: - Canonical MCP Tool Catalog

/// Returns the canonical agent-friendly MCP tools exposed by `vapor-browser`.
public func mcpToolDefinitions() -> [McpToolDefinition] {
    [
        McpToolDefinition(
            name: "browser_tabs",
            description: "List open browser tabs, optionally filtered by profile.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "profile": .object([
                        "type": .string("string"),
                        "description": .string("Optional profile name filter (e.g. 'default', 'work', 'claude:hraness')."),
                    ]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_open",
            description: "Open a new browser tab bound to an isolated persistent WebKit profile or a disposable ephemeral store.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("Initial URL to load (defaults to 'about:blank')."),
                    ]),
                    "profile": .object([
                        "type": .string("string"),
                        "description": .string("Profile name for cookie/storage isolation (defaults to 'default'). Mutually exclusive with ephemeral: true."),
                    ]),
                    "agentSessionID": .object(["type": .string("string"), "description": .string("The originating agent conversation or job ID.")]),
                    "reason": .object(["type": .string("string"), "description": .string("For persistent tabs, briefly explain the visit in history, for example, Check train departure times. Omit prompts, credentials, paths, and personal details.")]),
                    "ephemeral": .object([
                        "type": .string("boolean"),
                        "description": .string("When true, open the tab with a disposable non-persistent WebKit store (mutually exclusive with profile)."),
                    ]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_navigate",
            description: "Navigate an existing tab to a new URL. Increments the tab snapshot epoch and invalidates prior refs.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier returned by browser_open or browser_tabs."),
                    ]),
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("Destination URL to load."),
                    ]),
                ]),
                "required": .array([.string("tabId"), .string("url")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_snapshot",
            description: "Capture a compact, token-efficient interactive element tree (@e1, @e2, ...) and monotonic snapshot epoch for a tab.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "selector": .object([
                        "type": .string("string"),
                        "description": .string("Optional CSS selector to scope the snapshot to a subtree (e.g. 'main' or '#form')."),
                    ]),
                    "max_elements": .object([
                        "type": .string("integer"),
                        "description": .string("Optional maximum number of interactive elements to include (default 150)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_click",
            description: "Supply either ref and epoch or viewport coordinates x and y. Mixed targets and stale refs fail without a click.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"), "minLength": .int(1),
                        "description": .string("Target tab identifier."),
                    ]),
                    "ref": .object([
                        "type": .string("string"), "minLength": .int(1),
                        "description": .string("Element reference from the latest browser_snapshot, e.g. '@e1'."),
                    ]),
                    "epoch": .object([
                        "type": .string("integer"), "minimum": .int(0),
                        "description": .string("Snapshot epoch from browser_snapshot to guard against stale DOM actions."),
                    ]),
                    "x": .object([
                        "type": .string("number"),
                        "description": .string("Viewport X coordinate for coordinate-based click (must be paired with y)."),
                    ]),
                    "y": .object([
                        "type": .string("number"),
                        "description": .string("Viewport Y coordinate for coordinate-based click (must be paired with x)."),
                    ]),
                    "pointer": .object([
                        "type": .string("boolean"),
                        "description": .string("Send page-local pointer events before one click on a visible custom control. Check any prior action first. Leave verification to the person."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "minProperties": .int(3), "maxProperties": .int(4),
                "dependentRequired": .object([
                    "ref": .array([.string("epoch")]), "epoch": .array([.string("ref")]),
                    "x": .array([.string("y")]), "y": .array([.string("x")]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_type",
            description: "Type text into an input/textbox ref captured at a specific snapshot epoch, optionally submitting.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "ref": .object([
                        "type": .string("string"),
                        "description": .string("Element reference from the latest browser_snapshot, e.g. '@e2'."),
                    ]),
                    "text": .object([
                        "type": .string("string"),
                        "description": .string("Text value to type into the element."),
                    ]),
                    "epoch": .object([
                        "type": .string("integer"),
                        "description": .string("Snapshot epoch from browser_snapshot."),
                    ]),
                    "submit": .object([
                        "type": .string("boolean"),
                        "description": .string("Whether to press Enter / submit the enclosing form after typing (default false)."),
                    ]),
                ]),
                "required": .array([.string("tabId"), .string("ref"), .string("text"), .string("epoch")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_eval",
            description: "Evaluate a JavaScript expression inside the target tab and return its JSON-serializable result.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "expression": .object([
                        "type": .string("string"),
                        "description": .string("JavaScript expression or IIFE to evaluate."),
                    ]),
                ]),
                "required": .array([.string("tabId"), .string("expression")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_screenshot",
            description: "Capture a PNG screenshot of the target tab, optionally overlaying @eN ref badges. The image is returned in the response; the daemon never writes files.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "path": .object([
                        "type": .string("string"),
                        "description": .string("Optional file path for the PNG on the machine running the `vapor-browser mcp` stdio bridge, which writes it there. The daemon itself never writes files and ignores this over HTTP."),
                    ]),
                    "annotate": .object([
                        "type": .string("boolean"),
                        "description": .string("Whether to overlay @eN ref badges on interactive elements during capture (default false)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_press",
            description: "Dispatch a keyboard key press (e.g. 'Enter', 'Escape', 'Tab', 'ArrowDown') to the active element in a tab.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "key": .object([
                        "type": .string("string"),
                        "description": .string("DOM KeyboardEvent.key value, e.g. 'Enter', 'Escape', 'Tab'."),
                    ]),
                ]),
                "required": .array([.string("tabId"), .string("key")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_wait",
            description: "Wait until a CSS selector appears and/or text is visible in the tab, up to timeout seconds.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "selector": .object([
                        "type": .string("string"),
                        "description": .string("Optional CSS selector that must match an element."),
                    ]),
                    "text": .object([
                        "type": .string("string"),
                        "description": .string("Optional substring that must appear in document.body.innerText."),
                    ]),
                    "timeout": .object([
                        "type": .string("number"),
                        "description": .string("Maximum seconds to wait before timing out (default 10)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_back",
            description: "Navigate backward in the target tab's session history.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_reload",
            description: "Reload the current page in the target tab.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_logs",
            description: "Read passive diagnostic logs (console errors/warnings, uncaught page errors, failed network requests, dialogs) for a tab.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "clear": .object([
                        "type": .string("boolean"),
                        "description": .string("Whether to clear the tab's diagnostic buffer after reading (default false)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_close",
            description: "Close an open browser tab and release its resources.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier to close."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_show_window",
            description: "Show or hide the interactive WebKit browser window with a human handoff action footer (e.g. for human sign-in, 2FA, CAPTCHA, or visual inspection). Showing checks presence first: it waits while the person is away, waits briefly while they type, opens behind other apps during a call or screen share, and keeps keyboard focus during video. Without wait, the result carries a waitToken for browser_await_handoff. Hiding without a tabId hides every agent window.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Tab to show. Required when showing; omit it with visible false to hide every agent window."),
                    ]),
                    "visible": .object([
                        "type": .string("boolean"),
                        "description": .string("Whether the window should be shown (true) or hidden (false). Defaults to true."),
                    ]),
                    "message": .object([
                        "type": .string("string"),
                        "description": .string("Clear, specific 1-sentence instruction shown in the native handoff footer telling the human what to do."),
                    ]),
                    "wait": .object([
                        "type": .string("boolean"),
                        "description": .string("When true, wait for Return to agent (done, page stays open), or Cancel/close (cancelled, window hides), and return structured JSON { status, tabId, url, title }. For long waits, show without wait and call browser_await_handoff."),
                    ]),
                    "now": .object([
                        "type": .string("boolean"),
                        "description": .string("Show at once and take keyboard focus, even while the person is away, typing, or on a call."),
                    ]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
    ] + [BrowserReadCommand.tool] + WorkflowCommand.allCases.map(\.tool) + SessionCommand.allCases.map(\.tool) + SiteCapabilityCommand.allCases.map(\.tool)
        + PresentationCommand.allCases.map(\.tool)
}

// MARK: - Daemon HTTP / RPC Protocol Types

/// Typed command sent between CLI / stdio MCP bridge and the local `vapor-browser` daemon.
public enum DaemonCommand: Codable, Equatable, Sendable {
    case health
    case profiles
    case profileIcon(profile: String, icon: String)
    case sessions(profile: String, session: String?, limit: Int, offset: Int)
    case searchHistory(query: String, profile: String?, desktop: Bool, limit: Int, offset: Int)
    case requestHandoff(tabId: String, message: String)
    case sessionTabs
    case sessionNeeds
    case openSessionTab(link: BrowserSessionLink)
    case focusSessionRequest(link: BrowserSessionLink, requestId: String)
    case sessionTabAction(tabId: String, documentId: String, link: BrowserSessionLink, action: SessionTabAction, requestId: String? = nil)
    case pickElement(tabId: String, message: String)
    case sessionContext(id: String?)
    case article(documentId: String)
    case handoffStatus(id: String)
    case teachWorkflow(tabId: String, name: String)
    case browserRead(key: String, request: BrowserRead, recover: Bool)
    case listWorkflows(tabId: String)
    case runWorkflow(tabId: String, name: String, inputs: [String: String])
    case listTabs(profile: String?)
    /// `keepOpenOnTimeout`: when the page is still loading after the timeout, return the tab instead
    /// of closing it (used by `login`, which shows the window either way). A load that fails is
    /// always closed.
    case openTab(url: String, profile: String?, ephemeral: Bool? = nil, keepOpenOnTimeout: Bool? = nil, agentSessionID: String? = nil, reason: String? = nil)
    case navigate(tabId: String, url: String)
    case snapshot(tabId: String, selector: String? = nil, maxElements: Int? = nil)
    case click(tabId: String, ref: String, epoch: UInt64)
    case clickXY(tabId: String, x: Double, y: Double)
    // Use a distinct command so an older daemon cannot ignore the mode and issue a fast click.
    case pointerClick(tabId: String, target: ClickTarget)
    case type(tabId: String, ref: String, text: String, epoch: UInt64, submit: Bool)
    case eval(tabId: String, expression: String)
    case screenshot(tabId: String, path: String?, annotate: Bool = false)
    case press(tabId: String, key: String)
    case wait(tabId: String, selector: String?, text: String?, timeoutSecs: Double = 10.0)
    case back(tabId: String)
    case reload(tabId: String)
    case logs(tabId: String, clear: Bool = false)
    case closeTab(tabId: String)
    case showWindow(tabId: String?, visible: Bool, message: String? = nil, wait: Bool? = nil)
    /// Shows a tab's handoff window when the person can see it. `claim` fixes the instruction for a
    /// waiting agent; `now` skips the presence checks and takes focus at once.
    case presentWindow(tabId: String, message: String?, claim: Bool, now: Bool)
    /// Holds up to `timeoutSecs` for the person to finish the tab's handoff. Returns `needsYou` while waiting.
    case awaitHandoff(tabId: String, token: String?, timeoutSecs: Double)
    /// Reports whether the person is away, idle, typing, watching video, or on a call.
    case presence
    /// Lists agent tab windows that are visible, minimized, or waiting to be shown.
    case listWindows
    /// The passkeys a persistent profile holds (CLI only; not an MCP tool).
    case listPasskeys(profile: String)
    /// Deletes one of a persistent profile's passkeys from this Mac (CLI only).
    case deletePasskey(profile: String, credentialId: String)
    /// Scrolls an open tab or scrollable container while pumping animation frames for offscreen feeds.
    case scroll(ScrollRequest)
    /// Lists built-in and user-installed site capabilities.
    case opList(domain: String?, archetype: String? = nil)
    /// Inspects a site capability package by identifier.
    case opInspect(id: CapabilityId)
    /// Grades a site capability package's offline fixtures in QuickJS.
    case opTest(id: CapabilityId)
    /// Installs a pre-loaded user capability package (CLI only; zero caller file paths in daemon).
    case opInstall(package: CapabilityPackage)
    /// Reports profile-scoped operation outcomes without page data or viewer identifiers.
    case opHealth(profile: String)
    /// Publish or revert a local projector by its current revision. The CLI reads the editable files.
    case opRepair(package: CapabilityPackage, base: String)
    case opRestore(id: CapabilityId, base: String)
    /// Runs a site capability across the 4-rung escalation ladder.
    case opRun(CapabilityRunRequest)
    /// Prepares a two-phase confirmed write plan.
    case opPrepare(CapabilityPrepareRequest)
    /// Confirms, cancels, or reconciles a prepared write plan (CLI only).
    case opConfirm(CapabilityConfirmRequest)
    /// Captures secret-scrubbed network exchanges and DOM hints for capability scaffolding (CLI only).
    case opCapture(CapabilityCaptureRequest)
}

/// A saved passkey as `vapor-browser passkeys` lists it: no key material and no user handle.
public struct PasskeySummary: Codable, Equatable, Sendable {
    public let credentialId: String
    public let rpId: String
    /// The page that saved it; nil for a passkey saved before origins were recorded.
    public let origin: String?
    public let userName: String
    public let userDisplayName: String
    public let createdAt: Date
    public let storage: String

    public init(record: PasskeyRecord) {
        credentialId = record.credentialIDString
        rpId = record.rpID
        origin = record.origin
        userName = record.userName
        userDisplayName = record.userDisplayName
        createdAt = record.createdAt
        storage = record.keyStorage
    }
}

/// Typed response returned by the local `vapor-browser` daemon.
public struct DaemonResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let data: JSONValue?
    public let error: String?
    public let panelTabId: String?

    public init(ok: Bool, data: JSONValue? = nil, error: String? = nil, panelTabId: String? = nil) {
        self.ok = ok
        self.data = data
        self.error = error
        self.panelTabId = panelTabId
    }

    public static func success(_ data: JSONValue) -> DaemonResult {
        DaemonResult(ok: true, data: data, error: nil)
    }

    public static func failure(_ message: String) -> DaemonResult {
        DaemonResult(ok: false, data: nil, error: message)
    }
}

// MARK: - BrowserEngine Protocol & Result Types

public struct BrowserTabInfo: Codable, Equatable, Sendable {
    public let tabId: String
    public let profile: String
    public let url: String
    public let title: String
    public let epoch: UInt64
    /// Unique to this open tab in a persistent profile, including across daemon restarts.
    public let sessionId: String?
    /// Set when the tab was kept despite a problem, e.g. a load that timed out after the page committed.
    public let warning: String?

    public init(tabId: String, profile: String, url: String, title: String, epoch: UInt64, sessionId: String? = nil, warning: String? = nil) {
        self.tabId = tabId
        self.profile = profile
        self.url = url
        self.title = title
        self.epoch = epoch
        self.sessionId = sessionId
        self.warning = warning
    }

    public init(record: TabRecord) {
        self.tabId = record.tabId
        self.profile = record.profile
        self.url = record.url
        self.title = record.title
        self.epoch = record.epoch
        self.sessionId = nil
        self.warning = nil
    }
}

public struct BrowserActionResult: Codable, Equatable, Sendable {
    /// A submit event says nothing about whether the site accepted the form.
    public enum Submission: String, Codable, Sendable {
        case submitted, handled, blocked
        case noForm = "none"
    }

    public let tabId: String
    public let ref: String
    public let epoch: UInt64
    public let message: String
    public let submission: Submission?

    public init(tabId: String, ref: String, epoch: UInt64, message: String, submission: Submission? = nil) {
        self.tabId = tabId
        self.ref = ref
        self.epoch = epoch
        self.message = message
        self.submission = submission
    }
}

public struct BrowserEvalResult: Codable, Equatable, Sendable {
    public let tabId: String
    public let value: JSONValue

    public init(tabId: String, value: JSONValue) {
        self.tabId = tabId
        self.value = value
    }
}

public struct BrowserScreenshotResult: Codable, Equatable, Sendable {
    public let tabId: String
    public let mimeType: String
    public let base64Data: String
    public let savedPath: String?

    public init(
        tabId: String,
        mimeType: String = "image/png",
        base64Data: String,
        savedPath: String? = nil
    ) {
        self.tabId = tabId
        self.mimeType = mimeType
        self.base64Data = base64Data
        self.savedPath = savedPath
    }
}

/// Structured outcome returned when a human completes or cancels an interactive handoff (`login` or `show --wait`).
public struct HandoffResult: Codable, Equatable, Sendable {
    public let status: String
    public let tabId: String
    public let url: String
    public let title: String

    public init(status: String, tabId: String, url: String, title: String) {
        self.status = status
        self.tabId = tabId
        self.url = url
        self.title = title
    }
}

/// Default human-facing instruction messages displayed in the native handoff footer.
public enum HandoffDefaults {
    public static let loginMessage = "Sign in, then choose Return to agent."
    public static let showMessage = "Review this page, then choose Return to agent."
}

/// Errors thrown by default `BrowserEngine` extension methods when a backend does not implement an optional v1.1 capability.
public enum BrowserEngineError: Error, LocalizedError, Equatable, Sendable {
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let operation):
            return "Operation '\(operation)' is not supported by this browser engine"
        }
    }
}

/// Async backend abstraction for `vapor-browser`.
/// Enables full MCP & daemon testing against an in-memory mock engine without GUI windows.
public protocol BrowserEngine: Sendable {
    func openTab(url: String, profile: String?, ephemeral: Bool, keepOpenOnTimeout: Bool, agentSessionID: String?, reason: String?, link: BrowserSessionLink?) async throws -> BrowserTabInfo
    func requestHandoff(tabId: String, message: String) async throws -> HistoryHandoff
    func handoffStatus(id: String) async throws -> HistoryHandoff
    func profilesSummary() async throws -> JSONValue
    func setProfileIcon(profile: String, icon: String) async throws -> JSONValue
    func sessions(profile: String, session: String?, limit: Int, offset: Int) async throws -> JSONValue
    func searchHistory(query: String, profile: String?, desktop: Bool, limit: Int, offset: Int) async throws -> [HistoryVisit]
    func teachWorkflow(tabId: String, name: String) async throws -> JSONValue
    func browserRead(key: String, request: BrowserRead, recover: Bool) async throws -> BrowserReadReceipt
    func listWorkflows(tabId: String) async throws -> JSONValue
    func runWorkflow(tabId: String, name: String, inputs: [String: String]) async throws -> JSONValue
    func listTabs(profile: String?) async throws -> [BrowserTabInfo]
    func openTab(url: String, profile: String?) async throws -> BrowserTabInfo
    func openTab(url: String, profile: String?, ephemeral: Bool) async throws -> BrowserTabInfo
    func openTab(url: String, profile: String?, ephemeral: Bool, keepOpenOnTimeout: Bool) async throws -> BrowserTabInfo
    func navigate(tabId: String, url: String) async throws -> BrowserTabInfo
    func snapshot(tabId: String) async throws -> PageSnapshot
    func snapshot(tabId: String, selector: String?, maxElements: Int?) async throws -> PageSnapshot
    func click(tabId: String, ref: String, epoch: UInt64) async throws -> BrowserActionResult
    func clickXY(tabId: String, x: Double, y: Double) async throws -> String
    func pointerClick(tabId: String, target: ClickTarget) async throws -> String
    func type(tabId: String, ref: String, text: String, epoch: UInt64, submit: Bool) async throws -> BrowserActionResult
    func eval(tabId: String, expression: String) async throws -> BrowserEvalResult
    func screenshot(tabId: String, path: String?) async throws -> BrowserScreenshotResult
    func screenshot(tabId: String, path: String?, annotate: Bool) async throws -> BrowserScreenshotResult
    func press(tabId: String, key: String) async throws -> String
    func wait(tabId: String, selector: String?, text: String?, timeoutSecs: Double) async throws -> Bool
    func back(tabId: String) async throws -> String
    func reload(tabId: String) async throws -> String
    func logs(tabId: String, clear: Bool) async throws -> [DiagnosticEntry]
    func closeTab(tabId: String) async throws -> BrowserTabInfo
    func showWindow(tabId: String?, visible: Bool) async throws -> String
    func showWindow(tabId: String?, visible: Bool, message: String?) async throws -> String
    func showWindowAndWait(tabId: String?, message: String?) async throws -> HandoffResult
    func presentWindow(tabId: String, message: String?, claim: Bool, now: Bool) async throws -> PresentReply
    func awaitHandoff(tabId: String, token: String?, timeoutSecs: Double) async throws -> HandoffPoll
    func presence() async throws -> PresenceReport
    func listWindows() async throws -> [BrowserWindowInfo]
    func listPasskeys(profile: String) async throws -> [PasskeySummary]
    func deletePasskey(profile: String, credentialId: String) async throws -> Bool
    func scroll(request: ScrollRequest) async throws -> ScrollResult
    func opList(domain: String?, archetype: String?) async throws -> [CapabilitySummary]
    func opInspect(id: CapabilityId) async throws -> CapabilityPackage
    func opTest(id: CapabilityId?, package: CapabilityPackage?) async throws -> CapabilityGradeReport
    func opInstall(package: CapabilityPackage) async throws -> CapabilitySummary
    func opHealth(profile: String) async throws -> [CapabilityHealth]
    func opRepair(package: CapabilityPackage, base: String) async throws -> CapabilitySummary
    func opRestore(id: CapabilityId, base: String) async throws -> CapabilitySummary
    func opRun(request: CapabilityRunRequest) async throws -> CapabilityReceipt
    func opPrepare(request: CapabilityPrepareRequest) async throws -> CapabilityReceipt
    func opConfirm(request: CapabilityConfirmRequest) async throws -> CapabilityReceipt
    func opCapture(request: CapabilityCaptureRequest) async throws -> CapabilityCaptureSnapshot
}

public extension BrowserEngine {
    func openTab(url: String, profile: String?, ephemeral: Bool, keepOpenOnTimeout: Bool, agentSessionID: String?, reason: String?, link: BrowserSessionLink?) async throws -> BrowserTabInfo {
        try await openTab(url: url, profile: profile, ephemeral: ephemeral, keepOpenOnTimeout: keepOpenOnTimeout)
    }

    func requestHandoff(tabId: String, message: String) async throws -> HistoryHandoff {
        throw BrowserEngineError.unsupported("requestHandoff")
    }

    func handoffStatus(id: String) async throws -> HistoryHandoff {
        throw BrowserEngineError.unsupported("handoffStatus")
    }

    func listPasskeys(profile: String) async throws -> [PasskeySummary] {
        throw BrowserEngineError.unsupported("passkeys")
    }

    func presentWindow(tabId: String, message: String?, claim: Bool, now: Bool) async throws -> PresentReply {
        let text = try await showWindow(tabId: tabId, visible: true, message: message)
        let profile = try await listTabs(profile: nil).first { $0.tabId == tabId }?.profile ?? ""
        return PresentReply(message: text, tabId: tabId, profile: profile,
                            presentation: PresentationOutcome(mode: .shown), waitToken: UUID().uuidString)
    }

    /// Engines without handoff tracking finish at once, as their `showWindowAndWait` does.
    func awaitHandoff(tabId: String, token: String?, timeoutSecs: Double) async throws -> HandoffPoll {
        let tab = try await listTabs(profile: nil).first { $0.tabId == tabId }
        return HandoffPoll(status: "done", tabId: tabId, url: tab?.url ?? "", title: tab?.title ?? "")
    }

    func presence() async throws -> PresenceReport {
        throw BrowserEngineError.unsupported("presence")
    }

    func listWindows() async throws -> [BrowserWindowInfo] {
        throw BrowserEngineError.unsupported("windows")
    }

    func deletePasskey(profile: String, credentialId: String) async throws -> Bool {
        throw BrowserEngineError.unsupported("passkeys delete")
    }

    func scroll(request: ScrollRequest) async throws -> ScrollResult {
        throw BrowserEngineError.unsupported("scroll")
    }

    func opList(domain: String?, archetype: String?) async throws -> [CapabilitySummary] {
        throw BrowserEngineError.unsupported("op list")
    }

    func opInspect(id: CapabilityId) async throws -> CapabilityPackage {
        throw BrowserEngineError.unsupported("op inspect")
    }

    func opTest(id: CapabilityId?, package: CapabilityPackage?) async throws -> CapabilityGradeReport {
        throw BrowserEngineError.unsupported("op test")
    }

    func opInstall(package: CapabilityPackage) async throws -> CapabilitySummary {
        throw BrowserEngineError.unsupported("op install")
    }

    func opHealth(profile: String) async throws -> [CapabilityHealth] {
        throw BrowserEngineError.unsupported("op health")
    }

    func opRepair(package: CapabilityPackage, base: String) async throws -> CapabilitySummary {
        throw BrowserEngineError.unsupported("op repair")
    }

    func opRestore(id: CapabilityId, base: String) async throws -> CapabilitySummary {
        throw BrowserEngineError.unsupported("op restore")
    }

    func opRun(request: CapabilityRunRequest) async throws -> CapabilityReceipt {
        throw BrowserEngineError.unsupported("op run")
    }

    func opPrepare(request: CapabilityPrepareRequest) async throws -> CapabilityReceipt {
        throw BrowserEngineError.unsupported("op prepare")
    }

    func opConfirm(request: CapabilityConfirmRequest) async throws -> CapabilityReceipt {
        throw BrowserEngineError.unsupported("op confirm")
    }

    func opCapture(request: CapabilityCaptureRequest) async throws -> CapabilityCaptureSnapshot {
        throw BrowserEngineError.unsupported("op capture")
    }

    func setProfileIcon(profile: String, icon: String) async throws -> JSONValue { throw BrowserEngineError.unsupported("profile-icon") }
    func profilesSummary() async throws -> JSONValue { throw BrowserEngineError.unsupported("profiles") }
    func sessions(profile: String, session: String?, limit: Int, offset: Int) async throws -> JSONValue {
        throw BrowserEngineError.unsupported("history sessions")
    }

    func searchHistory(query: String, profile: String?, desktop: Bool, limit: Int, offset: Int) async throws -> [HistoryVisit] {
        throw BrowserEngineError.unsupported("searchHistory")
    }

    func teachWorkflow(tabId: String, name: String) async throws -> JSONValue {
        throw BrowserEngineError.unsupported("teach")
    }

    func browserRead(key: String, request: BrowserRead, recover: Bool) async throws -> BrowserReadReceipt {
        throw WorkflowProblem("This engine does not support table.sum@1.")
    }
    func listWorkflows(tabId: String) async throws -> JSONValue {
        throw BrowserEngineError.unsupported("capabilities")
    }

    func runWorkflow(tabId: String, name: String, inputs: [String: String]) async throws -> JSONValue {
        throw BrowserEngineError.unsupported("run")
    }

    func openTab(url: String, profile: String?, ephemeral: Bool) async throws -> BrowserTabInfo {
        try await openTab(url: url, profile: profile)
    }

    func openTab(url: String, profile: String?, ephemeral: Bool, keepOpenOnTimeout: Bool) async throws -> BrowserTabInfo {
        try await openTab(url: url, profile: profile, ephemeral: ephemeral)
    }

    func snapshot(tabId: String, selector: String?, maxElements: Int?) async throws -> PageSnapshot {
        try await snapshot(tabId: tabId)
    }

    func clickXY(tabId: String, x: Double, y: Double) async throws -> String {
        throw BrowserEngineError.unsupported("clickXY")
    }

    func pointerClick(tabId: String, target: ClickTarget) async throws -> String {
        throw BrowserEngineError.unsupported("pointerClick")
    }

    func screenshot(tabId: String, path: String?, annotate: Bool) async throws -> BrowserScreenshotResult {
        try await screenshot(tabId: tabId, path: path)
    }

    func press(tabId: String, key: String) async throws -> String {
        throw BrowserEngineError.unsupported("press")
    }

    func wait(tabId: String, selector: String?, text: String?, timeoutSecs: Double) async throws -> Bool {
        throw BrowserEngineError.unsupported("wait")
    }

    func back(tabId: String) async throws -> String {
        throw BrowserEngineError.unsupported("back")
    }

    func reload(tabId: String) async throws -> String {
        throw BrowserEngineError.unsupported("reload")
    }

    func logs(tabId: String, clear: Bool) async throws -> [DiagnosticEntry] {
        []
    }

    func showWindow(tabId: String?, visible: Bool, message: String?) async throws -> String {
        try await showWindow(tabId: tabId, visible: visible)
    }

    func showWindowAndWait(tabId: String?, message: String?) async throws -> HandoffResult {
        _ = try await showWindow(tabId: tabId, visible: true, message: message)
        let tabs = try await listTabs(profile: nil)
        let tab = tabId.flatMap { id in tabs.first(where: { $0.tabId == id }) } ?? tabs.last
        return HandoffResult(
            status: "done",
            tabId: tab?.tabId ?? tabId ?? "",
            url: tab?.url ?? "",
            title: tab?.title ?? ""
        )
    }
}

// MARK: - MCP JSON-RPC 2.0 Dispatcher

/// Pure MCP JSON-RPC 2.0 & Daemon command dispatcher backed by any `BrowserEngine`.
public struct McpDispatcher: Sendable {
    // The catalog is fixed for this build. Keep request IDs and per-client
    // session information outside the shared tool descriptions.
    private static let catalog: JSONValue = .array(mcpToolDefinitions().map {
        .object(["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.inputSchema])
    })

    public let engine: any BrowserEngine
    public let serverName: String
    public let serverVersion: String
    public let protocolVersion: String
    private let permitsLocalHistory: Bool
    private(set) var sessionClient: SessionBrowserClient?

    /// A dispatcher is shared across requests. Keep attribution on a request's
    /// own copy so a second client can never inherit a different session.
    public func forClient(_ client: SessionBrowserClient?) -> Self {
        var scoped = self
        scoped.sessionClient = client
        return scoped
    }

    public init(
        engine: any BrowserEngine,
        permitsLocalHistory: Bool = true,
        serverName: String = "vapor-browser",
        serverVersion: String = VaporBrowserVersion.current,
        protocolVersion: String = "2024-11-05"
    ) {
        self.permitsLocalHistory = permitsLocalHistory
        self.engine = engine
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.protocolVersion = protocolVersion
    }

    /// Handles a single JSON-RPC 2.0 request. Returns `nil` for notifications (no response required).
    public func handle(_ request: McpRequest) async -> McpResponse? {
        guard request.jsonrpc == "2.0" else {
            return .failure(
                id: request.id,
                error: McpError(code: McpError.invalidRequest, message: "Unsupported jsonrpc version '\(request.jsonrpc)'")
            )
        }

        switch request.method {
        case "initialize":
            let result: JSONValue = .object([
                "protocolVersion": .string(protocolVersion),
                "capabilities": .object([
                    "tools": .object([:]),
                ]),
                "serverInfo": .object([
                    "name": .string(serverName),
                    "version": .string(serverVersion),
                ]),
            ])
            return .success(id: request.id, result: result)

        case "notifications/initialized", "notifications/cancelled":
            // Notifications have no response.
            return nil

        case "ping":
            return .success(id: request.id, result: .object([:]))

        case "tools/list":
            return .success(id: request.id, result: .object(["tools": Self.catalog]))

        case "tools/call":
            return await handleToolCall(id: request.id, params: request.params)

        default:
            if request.id == nil {
                // Unknown notification — ignore per JSON-RPC 2.0.
                return nil
            }
            return .failure(
                id: request.id,
                error: McpError(code: McpError.methodNotFound, message: "Method not found: \(request.method)")
            )
        }
    }

    /// Decodes a raw JSON-RPC 2.0 UTF-8 payload, dispatches it, and encodes the response (if any).
    public func handleJSON(_ data: Data) async -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        let request: McpRequest
        do {
            request = try JSONDecoder().decode(McpRequest.self, from: data)
        } catch {
            let errResponse = McpResponse.failure(
                id: nil,
                error: McpError(code: McpError.parseError, message: "Invalid JSON-RPC payload: \(error.localizedDescription)")
            )
            return try? encoder.encode(errResponse)
        }

        guard let response = await handle(request) else {
            return nil
        }
        // Escaped slashes in a large base64 string force the client to
        // unescape and rebuild the entire string before it can save the PNG.
        if request.method == "tools/call", request.params?["name"]?.stringValue == "browser_screenshot" {
            encoder.outputFormatting.insert(.withoutEscapingSlashes)
            if let bytes = try? response.encodedScreenshot(using: encoder) { return bytes }
        }
        return try? encoder.encode(response)
    }

    // The native caller owns the session credential. The browser reports
    // only which persistent tab it opened for this session, never its URL.
    private func panelTab(_ tab: BrowserTabInfo, agentSessionID: String?) -> String? {
        guard let session = sessionClient?.link?.sessionId, tab.sessionId != nil,
              !StoreId.isEphemeralProfile(tab.profile), tab.warning == nil,
              agentSessionID == nil || agentSessionID == session else { return nil }
        return tab.tabId
    }

    // Keep large responses in their native type until the transport is known.
    // In-process callers need a JSON tree. The HTTP writer only needs bytes.
    private enum CommandReply: Sendable {
        case success(JSONValue)
        case failure(String)
        case payload(any Encodable & Sendable, panelTabId: String? = nil)

        func asResult() throws -> DaemonResult {
            switch self {
            case .success(let value): return .success(value)
            case .failure(let message): return .failure(message)
            case .payload(let value, let panel):
                return DaemonResult(ok: true, data: try JSONValue.fromEncodable(value), panelTabId: panel)
            }
        }

        private struct Success<Payload: Encodable>: Encodable {
            let ok = true
            let data: Payload
            let panelTabId: String?
        }

        func encoded(using encoder: JSONEncoder) throws -> Data {
            guard case .payload(let value, let panel) = self else { return try encoder.encode(asResult()) }
            func encode<Payload: Encodable>(_ data: Payload) throws -> Data {
                try encoder.encode(Success(data: data, panelTabId: panel))
            }
            do {
                if encoder.outputFormatting.contains(.withoutEscapingSlashes),
                   let shot = value as? BrowserScreenshotResult,
                   let bytes = try ScreenshotJSON.encode(shot.base64Data, field: "base64Data", envelope: {
                       try encode(BrowserScreenshotResult(tabId: shot.tabId, mimeType: shot.mimeType,
                                                          base64Data: "", savedPath: shot.savedPath))
                   }) { return bytes }
                return try encode(value)
            } catch {
                return try encoder.encode(DaemonResult.failure(error.localizedDescription))
            }
        }
    }

    /// Dispatches a typed `DaemonCommand` directly against the configured `BrowserEngine`.
    public func dispatchDaemonCommand(_ command: DaemonCommand) async -> DaemonResult {
        do { return try await reply(to: command).asResult() }
        catch { return .failure(error.localizedDescription) }
    }

    package func encodedReply(to command: DaemonCommand) async throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if case .screenshot = command { encoder.outputFormatting.insert(.withoutEscapingSlashes) }
        return try await reply(to: command).encoded(using: encoder)
    }

    private func reply(to command: DaemonCommand) async -> CommandReply {
        do {
            switch command {
            case .health:
                return .success(.object([
                    "status": .string("ok"),
                    "server": .string(serverName),
                    "version": .string(serverVersion),
                ]))
            case .profiles:
                guard permitsLocalHistory else { return .failure("Profiles require a local or authenticated listener.") }
                return .success(try await engine.profilesSummary())
            case .profileIcon(let profile, let icon):
                guard permitsLocalHistory else { return .failure("Profile icons require a local or authenticated listener.") }
                guard (try? StoreId.normalizeProfile(profile)) == profile, (1...261).contains(icon.utf8.count) else {
                    return .failure("Choose a named profile and a valid icon.")
                }
                return .success(try await engine.setProfileIcon(profile: profile, icon: icon))
            case .sessions(let profile, let session, let limit, let offset):
                guard permitsLocalHistory else { return .failure("History requires a local or authenticated listener.") }
                guard (try? StoreId.normalizeProfile(profile)) == profile,
                      session.map({ UUID(uuidString: $0) != nil }) ?? true, (1...100).contains(limit), offset >= 0
                else { return .failure("Invalid profile, session, or pagination.") }
                return .success(try await engine.sessions(profile: profile, session: session, limit: limit, offset: offset))
            case .searchHistory(let query, let profile, let desktop, let limit, let offset):
                guard permitsLocalHistory else { return .failure("History requires a local or authenticated listener.") }
                guard desktop == (profile == nil), !(profile ?? "ok").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf8.count <= 2048,
                      (1...100).contains(limit), offset >= 0 else { return .failure("Invalid history scope, query, or pagination.") }
                return .success(try await JSONValue.fromEncodable(engine.searchHistory(query: query, profile: profile, desktop: desktop, limit: limit, offset: offset), dateEncoding: .iso8601))
            case .requestHandoff(let tabId, let message):
                guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, message.utf8.count <= 2048 else { return .failure("Provide a short instruction for the person.") }
                return .success(try await JSONValue.fromEncodable(engine.requestHandoff(tabId: tabId, message: message), dateEncoding: .iso8601))
            case .listPasskeys(let profile):
                guard permitsLocalHistory else { return .failure("Passkeys require a local or authenticated listener.") }
                return .success(try await JSONValue.fromEncodable(engine.listPasskeys(profile: profile), dateEncoding: .iso8601))
            case .deletePasskey(let profile, let credentialId):
                guard permitsLocalHistory else { return .failure("Passkeys require a local or authenticated listener.") }
                guard Base64URL.decode(credentialId) != nil, !credentialId.isEmpty else {
                    return .failure("Give the credential ID that `vapor-browser passkeys <profile>` lists.")
                }
                let deleted = try await engine.deletePasskey(profile: profile, credentialId: credentialId)
                return .success(.object(["deleted": .bool(deleted), "profile": .string(profile), "credentialId": .string(credentialId)]))
            case .sessionTabs:
                return .payload(try await companionEngine().sessionTabs())
            case .sessionNeeds:
                return .payload(try await companionEngine().sessionNeeds())
            case .openSessionTab(let link):
                guard link.isValid else { return .failure("Choose an active session on this Mac.") }
                return .payload(try await companionEngine().openSessionTab(link: link))
            case let .focusSessionRequest(link, requestId):
                guard link.isValid, requestId.utf8.count == 64 else { return .failure("Choose the request again in Vapor.") }
                try await companionEngine().focusSessionRequest(link: link, requestId: requestId)
                return .success(.bool(true))
            case let .sessionTabAction(tabId, documentId, link, action, requestId):
                guard link.isValid, UUID(uuidString: documentId) != nil else {
                    return .failure("Choose the tab again in the session.")
                }
                let value = try await companionEngine().sessionTabAction(
                    tabId: tabId, documentId: documentId, link: link, action: action, requestId: requestId)
                return .payload(value)
            case let .pickElement(tabId, message):
                guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      BrowserHistoryPrivacy.canStoreHandoffMessage(message) else {
                    return .failure("Ask which element to select. Leave out private details.")
                }
                let answer = try await localSessionEngine().pickElement(
                    tabId: tabId, message: message, link: sessionClient?.link)
                return .payload(answer)
            case .sessionContext(let id):
                guard let link = sessionClient?.link, id.map({ UUID(uuidString: $0) != nil }) ?? true else {
                    return .failure("Run vapor-browser context inside the Vapor session that opened the tab.")
                }
                return .payload(try await localSessionEngine().sessionContext(link: link, id: id))
            case .article(let documentId):
                guard let link = sessionClient?.link, link.sessionId != nil, let id = UUID(uuidString: documentId) else {
                    return .failure("Choose the page with vapor-browser context in its original session.")
                }
                return .payload(try await localSessionEngine().article(link: link, documentId: id.uuidString))
            case .handoffStatus(let id):
                guard UUID(uuidString: id) != nil else { return .failure("Invalid handoff request ID.") }
                return .success(try await JSONValue.fromEncodable(engine.handoffStatus(id: id), dateEncoding: .iso8601))
            case .teachWorkflow(let tabId, let name):
                return .success(try await engine.teachWorkflow(tabId: tabId, name: name))
            case .browserRead(let key, let request, let recover):
                guard permitsLocalHistory else { return .failure("Browser reads require a local or authenticated listener.") }
                return .payload(try await engine.browserRead(key: key, request: request, recover: recover))
            case .listWorkflows(let tabId):
                return .success(try await engine.listWorkflows(tabId: tabId))
            case .runWorkflow(let tabId, let name, let inputs):
                return .success(try await engine.runWorkflow(tabId: tabId, name: name, inputs: inputs))
            case .listTabs(let profile):
                let tabs = try await engine.listTabs(profile: TabProfileFilter(profile).name)
                return .payload(tabs)
            case .openTab(let url, let profile, let ephemeral, let keepOpenOnTimeout, let agentSessionID, let reason):
                let isEphemeral = ephemeral ?? false
                if isEphemeral,
                   let profile,
                   !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return .failure("Cannot specify both 'profile' and 'ephemeral: true'; they are mutually exclusive.")
                }
                let tab = try await engine.openTab(
                    url: url, profile: profile, ephemeral: isEphemeral,
                    keepOpenOnTimeout: keepOpenOnTimeout ?? false, agentSessionID: agentSessionID, reason: reason,
                    link: sessionClient?.link
                )
                return .payload(tab, panelTabId: panelTab(tab, agentSessionID: agentSessionID))
            case .navigate(let tabId, let url):
                let tab = try await engine.navigate(tabId: tabId, url: url)
                return .payload(tab)
            case .snapshot(let tabId, let selector, let maxElements):
                let snap = try await engine.snapshot(tabId: tabId, selector: selector, maxElements: maxElements)
                return .payload(snap)
            case .click(let tabId, let ref, let epoch):
                let res = try await engine.click(tabId: tabId, ref: ref, epoch: epoch)
                return .payload(res)
            case .pointerClick(let tabId, let target):
                let msg = try await engine.pointerClick(tabId: tabId, target: target)
                return .success(.object(["message": .string(msg)]))
            case .clickXY(let tabId, let x, let y):
                let msg = try await engine.clickXY(tabId: tabId, x: x, y: y)
                return .success(.object(["message": .string(msg)]))
            case .type(let tabId, let ref, let text, let epoch, let submit):
                let res = try await engine.type(tabId: tabId, ref: ref, text: text, epoch: epoch, submit: submit)
                return .payload(res)
            case .eval(let tabId, let expression):
                let res = try await engine.eval(tabId: tabId, expression: expression)
                return .payload(res)
            case .screenshot(let tabId, _, let annotate):
                // The daemon never writes files; the CLI saves `--out` locally.
                let res = try await engine.screenshot(tabId: tabId, path: nil, annotate: annotate)
                return .payload(res)
            case .press(let tabId, let key):
                let msg = try await engine.press(tabId: tabId, key: key)
                return .success(.object(["message": .string(msg)]))
            case .wait(let tabId, let selector, let text, let timeoutSecs):
                let matched = try await engine.wait(tabId: tabId, selector: selector, text: text, timeoutSecs: timeoutSecs)
                return .success(.object(["matched": .bool(matched)]))
            case .back(let tabId):
                let msg = try await engine.back(tabId: tabId)
                return .success(.object(["message": .string(msg)]))
            case .reload(let tabId):
                let msg = try await engine.reload(tabId: tabId)
                return .success(.object(["message": .string(msg)]))
            case .logs(let tabId, let clear):
                let entries = try await engine.logs(tabId: tabId, clear: clear)
                return .payload(entries)
            case .closeTab(let tabId):
                let tab = try await engine.closeTab(tabId: tabId)
                return .payload(tab)
            case .showWindow(let tabId, let visible, let message, let wait):
                if visible && (wait == true) {
                    let handoff = try await engine.showWindowAndWait(tabId: tabId, message: message)
                    return .payload(handoff)
                }
                let msg = try await engine.showWindow(tabId: tabId, visible: visible, message: message)
                return .success(.object(["message": .string(msg)]))
            case let .presentWindow(tabId, message, claim, now):
                if let message, message.utf8.count > 2048 { return .failure("Keep the instruction under 2,048 bytes.") }
                return .payload(try await engine.presentWindow(tabId: tabId, message: message, claim: claim, now: now))
            case let .awaitHandoff(tabId, token, timeoutSecs):
                guard timeoutSecs.isFinite, (0...50).contains(timeoutSecs) else { return .failure("Wait between 0 and 50 seconds per request.") }
                return .payload(try await engine.awaitHandoff(tabId: tabId, token: token, timeoutSecs: timeoutSecs))
            case .presence:
                guard permitsLocalHistory else { return .failure("Presence requires a local or authenticated listener.") }
                return .payload(try await engine.presence())
            case .listWindows:
                return .payload(try await engine.listWindows())
            case .scroll(let request):
                let res = try await engine.scroll(request: request)
                return .payload(res)
            case .opList(let domain, let archetype):
                guard permitsLocalHistory else { return .failure("Site capabilities require a local or authenticated listener.") }
                let items = try await engine.opList(domain: domain, archetype: archetype)
                return .payload(items)
            case .opInspect(let id):
                guard permitsLocalHistory else { return .failure("Site capabilities require a local or authenticated listener.") }
                let pkg = try await engine.opInspect(id: id)
                return .payload(pkg)
            case .opTest(let id):
                guard permitsLocalHistory else { return .failure("Site capabilities require a local or authenticated listener.") }
                let report = try await engine.opTest(id: id, package: nil)
                return .payload(report)
            case .opInstall(let package):
                guard permitsLocalHistory else { return .failure("Installing capabilities requires a local or authenticated listener.") }
                let summary = try await engine.opInstall(package: package)
                return .payload(summary)
            case .opHealth(let profile):
                guard permitsLocalHistory else { return .failure("Site capabilities require a local or authenticated listener.") }
                return .payload(try await engine.opHealth(profile: profile))
            case .opRepair(let package, let base):
                guard permitsLocalHistory else { return .failure("Site capabilities require a local or authenticated listener.") }
                return .payload(try await engine.opRepair(package: package, base: base))
            case .opRestore(let id, let base):
                guard permitsLocalHistory else { return .failure("Site capabilities require a local or authenticated listener.") }
                return .payload(try await engine.opRestore(id: id, base: base))
            case .opRun(let request):
                guard permitsLocalHistory else { return .failure("Site capabilities require a local or authenticated listener.") }
                let receipt = try await engine.opRun(request: request)
                return .payload(receipt)
            case .opPrepare(let request):
                guard permitsLocalHistory else { return .failure("Site capabilities require a local or authenticated listener.") }
                let receipt = try await engine.opPrepare(request: request)
                return .payload(receipt)
            case .opConfirm(let request):
                guard permitsLocalHistory else { return .failure("Confirming writes requires a local or authenticated listener.") }
                let receipt = try await engine.opConfirm(request: request)
                return .payload(receipt)
            case .opCapture(let request):
                guard permitsLocalHistory else { return .failure("Capturing site capabilities requires a local or authenticated listener.") }
                let snapshot = try await engine.opCapture(request: request)
                return .payload(snapshot)
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Tool Dispatch

    private func handleToolCall(id: JSONRPCId?, params: JSONValue?) async -> McpResponse {
        guard let name = params?["name"]?.stringValue else {
            return .failure(
                id: id,
                error: McpError(code: McpError.invalidParams, message: "Missing required parameter 'name'")
            )
        }
        let toolResult: McpCallToolResult
        do {
            let raw = params?["arguments"] ?? .object([:])
            if name == "browser_tabs" || name == "browser_open" {
                try Self.validateTabArguments(raw, tool: name)
            }
            let args = raw.objectValue ?? [:]
            toolResult = try await executeTool(name: name, args: args)
        } catch let profileError as StoreIdError {
            return .failure(id: id, error: McpError(code: McpError.invalidParams, message: profileError.localizedDescription))
        } catch let paramError as WorkflowArgumentError {
            return .failure(id: id, error: McpError(code: McpError.invalidParams, message: paramError.localizedDescription))
        } catch let paramError as ToolParamError {
            return .failure(
                id: id,
                error: McpError(code: McpError.invalidParams, message: paramError.localizedDescription)
            )
        } catch {
            toolResult = .text(error.localizedDescription, isError: true)
        }

        return .success(id: id, result: toolResult.json)
    }

    /// Check the two tab tools against their declared optional fields before applying defaults.
    private static func validateTabArguments(_ raw: JSONValue, tool: String) throws {
        guard let args = raw.objectValue,
              let definition = catalog.arrayValue?.first(where: { $0["name"] == .string(tool) }),
              let properties = definition["inputSchema"]?["properties"]?.objectValue else {
            throw ToolParamError.missingOrInvalid("arguments", expected: "object")
        }
        for (key, value) in args {
            guard let type = properties[key]?["type"]?.stringValue else {
                throw ToolParamError.missingOrInvalid(key, expected: "an argument declared by " + tool)
            }
            switch (type, value) {
            case ("string", .string), ("boolean", .bool): break
            default: throw ToolParamError.missingOrInvalid(key, expected: type)
            }
        }
    }

    private func executeTool(name: String, args: [String: JSONValue]) async throws -> McpCallToolResult {
        let command: DaemonCommand?
        if name == BrowserReadCommand.name {
            command = try BrowserReadCommand.command(args)
        } else if let workflow = WorkflowCommand.allCases.first(where: { $0.toolName == name }) {
            command = try workflow.command(arguments: args)
        } else if let session = SessionCommand.allCases.first(where: { $0.toolName == name }) {
            command = try session.command(args)
        } else if let siteCap = SiteCapabilityCommand.allCases.first(where: { $0.toolName == name }) {
            command = try siteCap.command(args)
        } else if let presentation = PresentationCommand.allCases.first(where: { $0.toolName == name }) {
            command = try presentation.command(args)
        } else {
            command = nil
        }
        if let command {
            let result = await dispatchDaemonCommand(command)
            guard result.ok, let value = result.data else {
                return .text(result.error ?? "Command failed.", isError: true)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return .text(String(decoding: try encoder.encode(value), as: UTF8.self))
        }
        switch name {
        case "browser_tabs":
            let profile = args["profile"]?.stringValue
            let tabs = try await engine.listTabs(profile: TabProfileFilter(profile).name)
            if tabs.isEmpty {
                return .text("No open tabs.")
            }
            let lines = tabs.map { tab in
                "[\(tab.tabId) | profile: \(tab.profile) | epoch: \(tab.epoch)] \(tab.title.isEmpty ? "(untitled)" : tab.title) — \(tab.url)"
            }
            return .text(lines.joined(separator: "\n"))

        case "browser_open":
            let url = args["url"]?.stringValue ?? "about:blank"
            let profile = args["profile"]?.stringValue
            let ephemeral = args["ephemeral"]?.boolValue ?? false
            if let profile { _ = try StoreId.normalizeProfile(profile) }
            if ephemeral,
               let profile,
               !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                throw ToolParamError.missingOrInvalid(
                    "profile/ephemeral",
                    expected: "either 'profile' or 'ephemeral: true', not both"
                )
            }
            let tab = try await engine.openTab(url: url, profile: profile, ephemeral: ephemeral, keepOpenOnTimeout: false, agentSessionID: args["agentSessionID"]?.stringValue, reason: args["reason"]?.stringValue, link: sessionClient?.link)
            let opened = "Opened \(tab.tabId) (profile: \(tab.profile), epoch: \(tab.epoch)) -> \(tab.url)"
            let target = panelTab(tab, agentSessionID: args["agentSessionID"]?.stringValue).map { id in
                var result = ["panelTabId": JSONValue.string(id)]
                if let historyID = SessionPanel.historyID(tab.sessionId, address: tab.url) {
                    result["historySessionId"] = .string(historyID)
                }
                return result
            }
            return McpCallToolResult(content: [.text(tab.warning.map { "\(opened)\nWarning: \($0)" } ?? opened)],
                                     structuredContent: target)

        case "browser_navigate":
            let tabId = try requireString(args, "tabId")
            let url = try requireString(args, "url")
            let tab = try await engine.navigate(tabId: tabId, url: url)
            return .text("Navigated \(tab.tabId) to \(tab.url) (epoch: \(tab.epoch))")

        case "browser_snapshot":
            let tabId = try requireString(args, "tabId")
            let selector = args["selector"]?.stringValue
            let maxElements = args["max_elements"]?.intValue.map(Int.init)
            let snap = try await engine.snapshot(tabId: tabId, selector: selector, maxElements: maxElements)
            return .text(formatCompactTree(snap))

        case "browser_click":
            let tabId = try requireString(args, "tabId")
            var fields = args
            guard let pointer = (fields.removeValue(forKey: "pointer") ?? .bool(false)).boolValue,
                  let target = ClickTarget(arguments: fields) else {
                throw ToolParamError.missingOrInvalid("target", expected: "ref and epoch or x and y, with an optional pointer Boolean")
            }
            if pointer { return .text(try await engine.pointerClick(tabId: tabId, target: target)) }
            switch target {
            case let .point(x, y):
                return .text(try await engine.clickXY(tabId: tabId, x: x, y: y))
            case let .element(ref, epoch):
                let result = try await engine.click(tabId: tabId, ref: ref, epoch: epoch)
                return .text(result.message)
            }

        case "browser_type":
            let tabId = try requireString(args, "tabId")
            let ref = try requireString(args, "ref")
            // An explicit empty string clears the field, as it does in the CLI.
            guard let text = args["text"]?.stringValue else {
                throw ToolParamError.missingOrInvalid("text", expected: "a string")
            }
            let epoch = try requireUInt64(args, "epoch")
            guard args.count == (args["submit"] == nil ? 4 : 5),
                  let submit = (args["submit"] ?? .bool(false)).boolValue else {
                throw ToolParamError.missingOrInvalid("submit", expected: "an optional Boolean and no extra arguments")
            }
            let res = try await engine.type(tabId: tabId, ref: ref, text: text, epoch: epoch, submit: submit)
            return .text(res.message)

        case "browser_eval":
            let tabId = try requireString(args, "tabId")
            let expression = try requireString(args, "expression")
            let res = try await engine.eval(tabId: tabId, expression: expression)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let jsonData = try encoder.encode(res.value)
            let jsonText = String(decoding: jsonData, as: UTF8.self)
            return .text(jsonText)

        case "browser_screenshot":
            let tabId = try requireString(args, "tabId")
            let path = args["path"]?.stringValue
            let annotate = args["annotate"]?.boolValue ?? false
            // The daemon never writes files: `vapor-browser mcp` strips `path` and saves the image
            // on its own machine. A path that reaches the daemon is reported, not written.
            let res = try await engine.screenshot(tabId: tabId, path: nil, annotate: annotate)
            var blocks: [McpContentBlock] = [
                .image(base64Data: res.base64Data, mimeType: res.mimeType),
            ]
            if let path, !path.isEmpty {
                blocks.append(.text("Not saved to \(path): the daemon does not write files. Save the image from this response, or call through `vapor-browser mcp`, which writes `path` on your machine."))
            }
            return McpCallToolResult(content: blocks)

        case "browser_press":
            let tabId = try requireString(args, "tabId")
            let key = try requireString(args, "key")
            let msg = try await engine.press(tabId: tabId, key: key)
            return .text(msg)

        case "browser_wait":
            let tabId = try requireString(args, "tabId")
            let selector = args["selector"]?.stringValue
            let text = args["text"]?.stringValue
            guard (selector != nil && !(selector?.isEmpty ?? true)) || (text != nil && !(text?.isEmpty ?? true)) else {
                throw ToolParamError.missingOrInvalid("selector/text", expected: "at least one of 'selector' or 'text'")
            }
            let timeout = args["timeout"]?.doubleValue ?? args["timeoutSecs"]?.doubleValue ?? 10.0
            let matched = try await engine.wait(tabId: tabId, selector: selector, text: text, timeoutSecs: timeout)
            if matched {
                return .text("Wait condition matched on \(tabId)")
            } else {
                return .text("Timed out waiting for condition on \(tabId)", isError: true)
            }

        case "browser_back":
            let tabId = try requireString(args, "tabId")
            let msg = try await engine.back(tabId: tabId)
            return .text(msg)

        case "browser_reload":
            let tabId = try requireString(args, "tabId")
            let msg = try await engine.reload(tabId: tabId)
            return .text(msg)

        case "browser_logs":
            let tabId = try requireString(args, "tabId")
            let clear = args["clear"]?.boolValue ?? false
            let entries = try await engine.logs(tabId: tabId, clear: clear)
            if entries.isEmpty {
                return .text("No diagnostic logs.")
            }
            let lines = entries.map { entry -> String in
                var parts = ["[\(entry.kind.rawValue)]", entry.message]
                if let status = entry.status {
                    parts.append("(status \(status))")
                }
                if let url = entry.url, !url.isEmpty {
                    parts.append("— \(url)")
                }
                return parts.joined(separator: " ")
            }
            return .text(lines.joined(separator: "\n"))

        case "browser_close":
            let tabId = try requireString(args, "tabId")
            let tab = try await engine.closeTab(tabId: tabId)
            return .text("Closed \(tab.tabId) (profile: \(tab.profile))")

        case "browser_show_window", "browser_show":
            let tabId = args["tabId"]?.stringValue
            let visible = args["visible"]?.boolValue ?? true
            let message = args["message"]?.stringValue
            let wait = args["wait"]?.boolValue ?? false
            let now = args["now"]?.boolValue ?? false
            if visible {
                guard let tabId, !tabId.isEmpty else {
                    throw ToolParamError.missingOrInvalid("tabId", expected: "the tab to show; browser_windows lists them")
                }
                let reply = try await engine.presentWindow(tabId: tabId, message: message, claim: wait, now: now)
                if !wait {
                    let note = reply.presentation.mode == .shown ? "" : " " + reply.presentation.summary
                    let text = reply.message + note + " Wait with browser_await_handoff and waitToken \(reply.waitToken)."
                    let fields = try JSONValue.fromEncodable(reply).objectValue
                    return McpCallToolResult(content: [.text(text)], structuredContent: fields)
                }
                // Each check is short, so the wait survives the person taking hours.
                while true {
                    let poll = try await engine.awaitHandoff(tabId: tabId, token: reply.waitToken, timeoutSecs: 50)
                    guard poll.status == "needsYou" else {
                        let result = HandoffResult(status: poll.status, tabId: poll.tabId, url: poll.url, title: poll.title)
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.sortedKeys]
                        return .text(String(decoding: try encoder.encode(result), as: UTF8.self))
                    }
                }
            }
            let msg = try await engine.showWindow(tabId: tabId, visible: visible, message: message)
            return .text(msg)

        default:
            throw ToolParamError.unknownTool(name)
        }
    }

    private func requireString(_ args: [String: JSONValue], _ key: String) throws -> String {
        guard let val = args[key]?.stringValue, !val.isEmpty else {
            throw ToolParamError.missingOrInvalid(key, expected: "non-empty string")
        }
        return val
    }

    private func requireUInt64(_ args: [String: JSONValue], _ key: String) throws -> UInt64 {
        guard let val = args[key]?.uint64Value else {
            throw ToolParamError.missingOrInvalid(key, expected: "non-negative integer")
        }
        return val
    }
}

private enum ToolParamError: Error, LocalizedError {
    case missingOrInvalid(String, expected: String)
    case unknownTool(String)

    var errorDescription: String? {
        switch self {
        case .missingOrInvalid(let key, let expected):
            return "Missing or invalid argument '\(key)' (expected \(expected))"
        case .unknownTool(let name):
            return "Unknown tool '\(name)'"
        }
    }
}
