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
        guard !module.isEmpty, module.utf8.count <= maxModuleBytes else { throw EngramSandboxError.invalidModule }
        let effectiveInputLimit = max(1, min(maxInputBytes, maxInputJSONBytes))
        var remaining = effectiveInputLimit > maxJSONBytes ? 262_144 : 32_768
        var stringBytes = effectiveInputLimit
        try validate(input, depth: 0, remaining: &remaining, stringBytes: &stringBytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(input)
        guard json.count <= effectiveInputLimit else { throw EngramSandboxError.invalidInput }

        let source = Data(module.utf8)
        let header = [UInt32(source.count).bigEndian, UInt32(json.count).bigEndian]
        var request = header.withUnsafeBytes { Data($0) }
        request.append(source)
        request.append(json)
        let response = try runWorker(request)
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
        let process = Process()
        process.executableURL = try workerURL()
        process.environment = ["LC_ALL": "C"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        let output = Pipe()
        process.standardOutput = output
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
        let sent = request.withUnsafeBytes { buffer in
            var n = 0
            while n < buffer.count {
                let result = send(sockets[0], buffer.baseAddress!.advanced(by: n), buffer.count - n, sendFlags)
                if result < 0 && errno == EINTR { continue }
                if result <= 0 { return false }
                n += result
            }
            return true
        }
        _ = shutdown(sockets[0], Int32(SHUT_WR))
        // Close the writer end before draining stdout so Darwin AF_UNIX sockets always deliver EOF.
        try? writer.close()
        writerClosed = true
        let result = Result { try output.fileHandleForReading.readToEnd() ?? Data() }
        finished.wait()
        let data = try result.get()
        guard sent else { throw EngramSandboxError.unavailable }
        guard process.terminationReason == .exit else { throw EngramSandboxError.limitExceeded }
        switch process.terminationStatus {
        case 0: return data
        case 1: throw EngramSandboxError.invalidModule
        case 2: throw EngramSandboxError.missingTransform
        case 3: throw EngramSandboxError.invalidResult
        case 4: throw EngramSandboxError.limitExceeded
        case 5: throw EngramSandboxError.invalidInput
        default: throw EngramSandboxError.unavailable
        }
    }
}
