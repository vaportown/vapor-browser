// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore

extension SessionPanel {
    static func local(_ endpoint: String) -> Self? {
        guard let url = URL(string: endpoint) else { return nil }
        let environment = ProcessInfo.processInfo.environment
        func run(_ args: [String], _ body: JSONValue?) throws -> Data {
            // Use the installed client, not a workspace command or a shell.
            // Its session actor rejects expired credentials without falling
            // back to person authority. Keep credentials out of argv.
            let client = Process()
            client.executableURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/vapor")
            client.arguments = args
            client.environment = environment.filter {
                if args == ["--help"] { return ["HOME", "TMPDIR"].contains($0.key) }
                return ["HOME", "TMPDIR", "VAPOR_SESSION_ID", "VAPOR_DAEMON_URL", "VAPOR_TASK_ID"].contains($0.key)
                    || Self.credentials.contains($0.key)
            }
            let input = Pipe(), output = Pipe()
            client.standardInput = input
            client.standardOutput = output
            client.standardError = FileHandle.nullDevice
            let failure = WorkflowProblem("Check the Vapor session and open Links before trying again.")
            let payload = try body.map { try JSONEncoder().encode($0) } ?? Data()
            guard payload.count <= 2 * 1024 * 1024,
                  fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw failure }
            try client.run()
            let deadline = DispatchWorkItem {
                if client.isRunning { kill(client.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: deadline)
            defer {
                deadline.cancel()
                if client.isRunning { client.terminate() }
            }
            // Vapor consumes all of stdin before it writes the JSON reply.
            try input.fileHandleForWriting.write(contentsOf: payload)
            try input.fileHandleForWriting.close()
            var response = Data()
            while let part = try output.fileHandleForReading.read(upToCount: 65536), !part.isEmpty {
                guard response.count + part.count <= 2 * 1024 * 1024 else { throw failure }
                response.append(part)
            }
            client.waitUntilExit()
            guard client.terminationStatus == 0 else { throw failure }
            return response
        }
        return Self(endpoint: url, environment: environment) { args, body in
            let response: Data
            do { response = try run(args, body) }
            catch {
                if args == ["panel", "context"], let help = try? run(["--help"], nil),
                   Self.lacksContextCommand(help) { throw MissingContextCommand() }
                throw error
            }
            return try JSONDecoder().decode(JSONValue.self, from: response)
        }
    }

    func reportOpen(_ id: String, historySessionID: String?) {
        if !pinBrowser(tabId: id, historySessionID: historySessionID, databaseURL: BrowserHistoryStore.defaultDatabaseURL) {
            logStderr("Tab opened. Check the session panel in Vapor.")
        }
    }
}
