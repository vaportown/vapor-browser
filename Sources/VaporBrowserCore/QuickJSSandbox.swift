// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum EngramSandboxError: Error, LocalizedError, Equatable {
    case invalidInput, invalidModule, missingTransform, invalidResult, limitExceeded, unavailable

    public var errorDescription: String? {
        switch self {
        case .invalidInput: "Provide JSON within the fixture size, depth and safe-number limits."
        case .invalidModule: "The JavaScript module failed to load or execute synchronously."
        case .missingTransform: "Export a synchronous function named transform."
        case .invalidResult: "The transform must return a bounded JSON value with finite, representable numbers."
        case .limitExceeded: "The transform exceeded its resource budget."
        case .unavailable: "The bundled Engram worker could not run."
        }
    }
}

public enum EngramSandbox {
    public static let maxModuleBytes = 64 * 1024
    public static let maxJSONBytes = 256 * 1024
    public static let maxInputJSONBytes = 4 * 1024 * 1024
    private static let safeInteger: Int64 = 9_007_199_254_740_991
    private final class BundleMarker: NSObject {}

    /// Evaluates a local ES module in a fresh QuickJS process with a JSON-only boundary.
    public static func transform(
        module: String,
        input: JSONValue,
        maxInputBytes: Int = EngramSandbox.maxJSONBytes
    ) throws -> JSONValue {
        try checkModule(module)
        let json = try encode(input, maxInputBytes: maxInputBytes)
        let source = Data(module.utf8)
        let header = [UInt32(source.count).bigEndian, UInt32(json.count).bigEndian]
        var request = header.withUnsafeBytes { Data($0) }
        request.append(source)
        request.append(json)
        return try decode(runWorker(request))
    }

    /// Evaluates one module against each input, in input order. A worker process serves the
    /// whole list and gives every input a fresh QuickJS runtime with the same CPU, heap, output
    /// and wall clock limits as `transform(module:input:maxInputBytes:)`. Only inputs for the
    /// same module share a process. If a worker stops while it evaluates an input, that input
    /// (the first unanswered one) reports how the worker stopped, and a new worker continues
    /// with the rest. An input the stopped worker never received is sent to a new worker once.
    public static func transform(
        module: String,
        inputs: [JSONValue],
        maxInputBytes: Int = EngramSandbox.maxJSONBytes
    ) throws -> [Result<JSONValue, EngramSandboxError>] {
        try checkModule(module)
        var results = [Result<JSONValue, EngramSandboxError>?](repeating: nil, count: inputs.count)
        var pending: [(index: Int, json: Data)] = []
        for (index, input) in inputs.enumerated() {
            do {
                pending.append((index, try encode(input, maxInputBytes: maxInputBytes)))
            } catch {
                results[index] = .failure(error as? EngramSandboxError ?? .invalidInput)
            }
        }
        var next = 0
        var resent: Int?
        while next < pending.count {
            let run = try runBatchWorker(module: Data(module.utf8), inputs: pending[next...].map(\.json))
            for answer in run.answers {
                results[pending[next].index] = answer.flatMap { data in Result { try decode(data) }.mapError { $0 as? EngramSandboxError ?? .invalidResult } }
                next += 1
            }
            guard next < pending.count, let stopped = run.stopped else { continue }
            if run.unsent, resent != next {
                // The worker stopped before it received this input, so the input never ran.
                resent = next
            } else {
                results[pending[next].index] = .failure(stopped)
                next += 1
            }
        }
        return results.map { $0! }
    }

    private static func checkModule(_ module: String) throws {
        guard !module.isEmpty, module.utf8.count <= maxModuleBytes else { throw EngramSandboxError.invalidModule }
    }

    private static func encode(_ input: JSONValue, maxInputBytes: Int) throws -> Data {
        let effectiveInputLimit = max(1, min(maxInputBytes, maxInputJSONBytes))
        var remaining = effectiveInputLimit > maxJSONBytes ? 262_144 : 32_768
        var stringBytes = effectiveInputLimit
        try validate(input, depth: 0, remaining: &remaining, stringBytes: &stringBytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(input)
        guard json.count <= effectiveInputLimit else { throw EngramSandboxError.invalidInput }
        return json
    }

    private static func decode(_ response: Data) throws -> JSONValue {
        guard response.count <= maxJSONBytes, let value = try? JSONDecoder().decode(JSONValue.self, from: response) else {
            throw EngramSandboxError.invalidResult
        }
        return value
    }

    private static func validate(_ value: JSONValue, depth: Int, remaining: inout Int, stringBytes: inout Int) throws {
        guard depth <= 64, remaining > 0 else { throw EngramSandboxError.invalidInput }
        remaining -= 1
        switch value {
        case .int(let i):
            guard (-safeInteger...safeInteger).contains(i) else { throw EngramSandboxError.invalidInput }
        case .double(let d):
            guard d.isFinite, d.rounded() != d || abs(d) <= Double(safeInteger) else { throw EngramSandboxError.invalidInput }
        case .array(let values):
            for child in values { try validate(child, depth: depth + 1, remaining: &remaining, stringBytes: &stringBytes) }
        case .object(let fields):
            for (key, child) in fields {
                guard key.utf8.count <= stringBytes else { throw EngramSandboxError.invalidInput }
                stringBytes -= key.utf8.count
                try validate(child, depth: depth + 1, remaining: &remaining, stringBytes: &stringBytes)
            }
        case .string(let value):
            guard value.utf8.count <= stringBytes else { throw EngramSandboxError.invalidInput }
            stringBytes -= value.utf8.count
        case .null, .bool: break
        }
    }

    private static func workerURL() throws -> URL {
        // XCTest hosts load the package from a test bundle beside the SwiftPM products.
        // App and CLI launches resolve the sibling of their actual executable, including symlink installs.
        var directory: URL?
        #if canImport(Darwin)
        let bundle = Bundle(for: BundleMarker.self).bundleURL
        if bundle.pathExtension == "xctest" { directory = bundle.deletingLastPathComponent() }
        #endif
        if directory == nil { directory = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() }
        guard let url = directory?.appendingPathComponent("vapor-engram-worker"),
              FileManager.default.isExecutableFile(atPath: url.path) else { throw EngramSandboxError.unavailable }
        return url
    }

    private static func runWorker(_ request: Data) throws -> Data {
        var sent = false
        var data: Data?
        let process = try launchWorker(arguments: []) { worker in
            sent = worker.send(request)
            worker.finishInput()
            data = worker.readToEnd()
        }
        guard let data, sent else { throw EngramSandboxError.unavailable }
        guard process.terminationReason == .exit else { throw EngramSandboxError.limitExceeded }
        if let error = status(process.terminationStatus) { throw error }
        return data
    }

    /// Answers inputs in order until the worker stops. When it stops early, `stopped` says how,
    /// and `unsent` says whether it stopped before receiving the first unanswered input.
    /// The host sends one input, then reads its answer, on the calling thread, so the worker
    /// never waits on another thread for its next input and neither side can fill a full pipe.
    private static func runBatchWorker(
        module: Data, inputs: [Data]
    ) throws -> (answers: [Result<Data, EngramSandboxError>], stopped: EngramSandboxError?, unsent: Bool) {
        func frame(_ bytes: Data) -> Data { withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) } + bytes }
        var answers: [Result<Data, EngramSandboxError>] = []
        var unsent = false
        let process = try launchWorker(arguments: ["--batch"]) { worker in
            guard worker.send(frame(module)) else { unsent = true; return }
            for json in inputs {
                batchTestHook?(worker.pid, answers.count, false)
                guard worker.send(frame(json)) else { unsent = true; return }
                batchTestHook?(worker.pid, answers.count, true)
                guard let head = worker.read(5), head.count == 5 else { return }
                let code = Int32(head[head.startIndex])
                let length = head.dropFirst().reduce(0) { $0 << 8 | Int($1) }
                guard length <= maxJSONBytes, let body = worker.read(length), body.count == length else { return }
                answers.append(status(code).map { .failure($0) } ?? .success(body))
            }
            worker.finishInput()
        }
        guard answers.count < inputs.count else { return (answers, nil, false) }
        let stopped: EngramSandboxError = process.terminationReason != .exit
            ? .limitExceeded : status(process.terminationStatus) ?? .unavailable
        return (answers, stopped, unsent)
    }

    /// Tests only: called with the worker's process ID, the input's position in this worker's
    /// batch, and whether the input was sent yet, before and after each input is sent.
    static var batchTestHook: (@Sendable (_ pid: Int32, _ position: Int, _ sent: Bool) -> Void)? {
        get { hookLock.withLock { hookStorage.value } }
        set { hookLock.withLock { hookStorage.value = newValue } }
    }
    private final class HookStorage: @unchecked Sendable { var value: (@Sendable (Int32, Int, Bool) -> Void)? }
    private static let hookLock = NSLock()
    private static let hookStorage = HookStorage()

    private static func status(_ code: Int32) -> EngramSandboxError? {
        switch code {
        case 0: nil
        case 1: .invalidModule
        case 2: .missingTransform
        case 3: .invalidResult
        case 4: .limitExceeded
        case 5: .invalidInput
        default: .unavailable
        }
    }

    private struct WorkerChannel {
        let pid: Int32
        let send: (Data) -> Bool
        /// Reads exactly `count` bytes, or what remains before EOF.
        let read: (Int) -> Data?
        let readToEnd: () -> Data?
        let finishInput: () -> Void
    }

    /// Starts a worker, lets `exchange` write its standard input and read its output on the
    /// calling thread, then closes both and waits for the worker to exit.
    private static func launchWorker(arguments: [String], exchange: (WorkerChannel) -> Void) throws -> Process {
        let process = Process()
        process.executableURL = try workerURL()
        process.arguments = arguments
        process.environment = ["LC_ALL": "C"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        // Writing to a closed stdin must never deliver SIGPIPE to the host process.
        var sockets: [Int32] = [-1, -1]
        #if canImport(Darwin)
        let socketType = SOCK_STREAM
        let sendFlags: Int32 = 0
        #else
        let socketType = Int32(SOCK_STREAM.rawValue)
        let sendFlags = Int32(MSG_NOSIGNAL)
        #endif
        guard socketpair(AF_UNIX, socketType, 0, &sockets) == 0 else { throw EngramSandboxError.unavailable }
        _ = fcntl(sockets[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(sockets[1], F_SETFD, FD_CLOEXEC)
        let writer = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
        let reader = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        var readerClosed = false
        var writerClosed = false
        defer {
            if !readerClosed { try? reader.close() }
            if !writerClosed { try? writer.close() }
        }
        #if canImport(Darwin)
        var enabled: Int32 = 1
        guard setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0 else {
            throw EngramSandboxError.unavailable
        }
        #endif
        process.standardInput = reader
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { throw EngramSandboxError.unavailable }
        try? reader.close()
        readerClosed = true
        let descriptor = sockets[0]
        let source = pipe.fileHandleForReading
        func finishInput() {
            guard !writerClosed else { return }
            _ = shutdown(descriptor, Int32(SHUT_WR))
            // Close the writer end before draining stdout so Darwin AF_UNIX sockets always deliver EOF.
            try? writer.close()
            writerClosed = true
        }
        exchange(WorkerChannel(
            pid: process.processIdentifier,
            send: { data in
                data.withUnsafeBytes { buffer in
                    var n = 0
                    while n < buffer.count {
                        let result = send(descriptor, buffer.baseAddress!.advanced(by: n), buffer.count - n, sendFlags)
                        if result < 0 && errno == EINTR { continue }
                        if result <= 0 { return false }
                        n += result
                    }
                    return true
                }
            },
            read: { count in
                var data = Data()
                while data.count < count {
                    guard let chunk = try? source.read(upToCount: count - data.count), !chunk.isEmpty else { break }
                    data.append(chunk)
                }
                return data
            },
            readToEnd: { try? source.readToEnd() ?? Data() },
            finishInput: finishInput
        ))
        // A worker that stopped early gets EOF; drain what is left so it never blocks on a full pipe.
        finishInput()
        _ = try? source.readToEnd()
        finished.wait()
        return process
    }
}
