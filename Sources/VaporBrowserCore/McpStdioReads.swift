// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Dispatch
import Foundation

extension McpRequest {
    package var toolName: String? {
        guard method == "tools/call", let name = params?["name"]?.stringValue, !name.isEmpty else { return nil }
        return name
    }

    /// Only known reads on a specific tab may pass a wait in another tab.
    /// Keep snapshots in order because they refresh element references.
    package var readTab: String? {
        guard jsonrpc == "2.0", id != nil, let args = params?["arguments"]?.objectValue,
              let tab = args["tabId"]?.stringValue, !tab.isEmpty else { return nil }
        switch toolName {
        case "browser_snapshot", "browser_wait":
            return tab
        case "browser_logs" where args["clear"] == nil || args["clear"] == .bool(false):
            return tab
        default:
            return nil
        }
    }
}

/// One reader per stdio connection. Only the blocking reader waits for
/// capacity. WebKit and the cooperative executor stay free to finish work.
package enum McpStdioReads {
    package static let capacity = 4

    private struct Pending {
        let task: Task<Void, Never>
        let written: DispatchGroup
    }

    package static func run(
        read: () -> Data?,
        reply: @escaping @Sendable (Data, String?) async -> Data?,
        write: @escaping @Sendable (Data) -> Void
    ) {
        let output = DispatchQueue(label: "vapor-browser.mcp.stdout")
        let available = DispatchSemaphore(value: capacity)
        var pending: [String: Pending] = [:]

        func drain() {
            for last in pending.values { last.written.wait() }
            pending.removeAll(keepingCapacity: true)
        }

        while let data = read() {
            let request = try? JSONDecoder().decode(McpRequest.self, from: data)
            let tab = request?.readTab
            let name = request?.toolName
            if tab == nil { drain() }
            available.wait()
            pending = pending.filter { $0.value.written.wait(timeout: .now()) != .success }
            let previous = tab.flatMap { pending[$0]?.task }
            let written = DispatchGroup()
            written.enter()
            let task = Task.detached {
                await previous?.value
                let line = await reply(data, name)
                // Each successor enqueues after its predecessor. A full pipe
                // keeps its slot occupied until the whole line is written.
                output.async {
                    if let line, !line.isEmpty { write(line) }
                    written.leave()
                    available.signal()
                }
            }
            if let tab {
                pending[tab] = Pending(task: task, written: written)
            } else {
                written.wait()
            }
        }
        drain()
    }
}
