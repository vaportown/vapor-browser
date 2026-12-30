// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import Foundation
import VaporBrowserCore

/// Newline-delimited JSON-RPC 2.0 stdio bridge for MCP clients
/// (Claude Code, Codex, Antigravity, OpenCode, Cursor, Windsurf, Zed, Goose).
///
/// Strictly keeps all diagnostic output on `stderr` and writes only valid JSON-RPC 2.0
/// responses to `stdout`.
enum McpStdio {
    /// Runs the stdio MCP bridge forwarding requests to a running `vapor-browser serve` daemon
    /// via `POST <daemonURL>/mcp`.
    static func runDaemonProxy(daemonURL: String) {
        let baseURL = daemonURL.hasSuffix("/") ? String(daemonURL.dropLast()) : daemonURL
        let daemonBase = baseURL.hasSuffix("/mcp") ? String(baseURL.dropLast(4)) : baseURL
        let mcpEndpoint = baseURL.hasSuffix("/mcp") ? baseURL : "\(baseURL)/mcp"
        guard let url = URL(string: mcpEndpoint) else {
            logStderr("Invalid daemon URL: '\(daemonURL)'")
            return
        }

        ensureLocalDaemonRunning(daemonURL: daemonBase)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3600
        config.timeoutIntervalForResource = 3600
        var template = URLRequest(url: url)
        let delegate = SessionBrowserRequest.attach(to: &template)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        logStderr("MCP stdio bridge started (forwarding to \(mcpEndpoint))")

        template.timeoutInterval = config.timeoutIntervalForRequest
        template.httpMethod = "POST"
        template.setValue("application/json", forHTTPHeaderField: "Content-Type")
        template.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = daemonAuthToken() {
            template.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        serve { [template] requestData, toolName in
            var request = template
            request.httpBody = requestData
            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse {
                    // A notification can be acknowledged without a body.
                    // A caller waiting on an ID still needs a terminal result.
                    if http.statusCode == 202 || data.isEmpty {
                        return errorResponse(
                            requestData: requestData,
                            message: "Daemon returned HTTP \(http.statusCode) without a JSON-RPC reply."
                        )
                    }
                    if http.statusCode >= 400 {
                        let bodyStr = String(decoding: data, as: UTF8.self)
                        return errorResponse(
                            requestData: requestData,
                            message: "Daemon returned HTTP \(http.statusCode): \(bodyStr)"
                        )
                    }
                }
                if toolName == "browser_type",
                   let call = try? JSONDecoder().decode(McpRequest.self, from: requestData),
                   submitsText(call), call.id != nil {
                    guard let reply = try? JSONDecoder().decode(McpResponse.self, from: data),
                          reply.jsonrpc == "2.0", reply.id == call.id,
                          hasTypeReply(reply)
                    else {
                        return errorResponse(requestData: requestData, message: "Invalid daemon reply.")
                    }
                }
                if toolName == "browser_open", let page = SessionPanel.openedPage(request: requestData, reply: data) {
                    SessionPanel.local(mcpEndpoint)?.reportOpen(page.tabID, historySessionID: page.historySessionID)
                }
                return data
            } catch {
                logStderr("Failed to forward MCP request to \(mcpEndpoint): \(error.localizedDescription)")
                return errorResponse(
                    requestData: requestData,
                    message: "Cannot reach vapor-browser daemon at \(baseURL) (\(error.localizedDescription)). Start it with `vapor-browser serve` or run `vapor-browser mcp --standalone`."
                )
            }
        }
        logStderr("MCP stdio bridge reached EOF; exiting.")
    }

    /// Runs an in-process `WebKitEngine` + `McpDispatcher` over stdio without a separate daemon.
    @MainActor
    static func runStandalone() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let engine = WebKitEngine()
        let delegate = DaemonAppDelegate()
        delegate.allowTermination = true
        delegate.attach(engine)
        app.delegate = delegate
        installStandardMenus(quitTitle: "Quit Vapor Browser")
        let dispatcher = McpDispatcher(engine: engine).forClient(SessionBrowserClient(loopback: true, headers: [:]))

        logStderr("MCP stdio standalone server started (in-process WebKitEngine)")

        DispatchQueue.global(qos: .userInitiated).async {
            serve { payload, _ in await dispatcher.handleJSON(payload) }
            logStderr("MCP stdio standalone server reached EOF; exiting.")
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }

        withExtendedLifetime(delegate) { app.run() }
    }

    private static func serve(_ dispatch: @escaping @Sendable (Data, String?) async -> Data?) {
        McpStdioReads.run(read: readRequest, reply: { original, name in
            // Save screenshots on the agent's machine. Keep file writes in input order.
            let local = name == "browser_screenshot" || name == nil
                ? McpClientScreenshot.extractPath(from: original) : nil
            guard let response = await dispatch(local?.forwarded ?? original, name), !response.isEmpty else { return nil }
            if let local {
                return McpClientScreenshot.saveImage(response: response, to: local.path, write: writeLocalFile)
            }
            return ToolOutputCap.capMcpResponse(response, toolName: name)
        }, write: writeStdoutLine)
    }

    private static func readRequest() -> Data? {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return Data(trimmed.utf8) }
        }
        return nil
    }

    private static func writeLocalFile(_ data: Data, _ path: String) throws {
        let fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func writeStdoutLine(_ data: Data) {
        var output = data
        if output.last != UInt8(ascii: "\n") {
            output.append(UInt8(ascii: "\n"))
        }
        FileHandle.standardOutput.write(output)
    }

    private static func hasTypeReply(_ reply: McpResponse) -> Bool {
        if reply.error != nil { return reply.result == nil }
        guard let first = reply.result?["content"]?.arrayValue?.first else { return false }
        return first["type"]?.stringValue == "text" && first["text"]?.stringValue?.isEmpty == false
    }

    private static func submitsText(_ request: McpRequest) -> Bool {
        request.toolName == "browser_type" && request.params?["arguments"]?["submit"]?.boolValue == true
    }

    private static func errorResponse(requestData: Data, message: String) -> Data? {
        let request = try? JSONDecoder().decode(McpRequest.self, from: requestData)
        if let request, request.id == nil { return nil }
        let detail = request.map(submitsText) == true ? lostSubmitReply + " " + message : message
        let errResp = McpResponse.failure(
            id: request?.id,
            error: McpError(code: McpError.internalError, message: detail)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(errResp)
    }
}
