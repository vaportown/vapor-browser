// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import Foundation
import XCTest
@testable import VaporBrowserRemoteView

/// Each fixture starts without inherited environment variables. The process
/// deadline bounds reads and writes, including a peer frozen in a partial record.
final class ViewLabPipe {
    private enum Failure: Error { case launch, record }
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let finished = DispatchSemaphore(value: 0)
    private var deadline: DispatchWorkItem?

    init(path: String, name: String) throws {
        guard path.hasPrefix("/"), path.hasSuffix("/" + name), FileManager.default.isExecutableFile(atPath: path)
        else { throw Failure.launch }
        process.executableURL = URL(fileURLWithPath: path)
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = output
        process.terminationHandler = { [finished] _ in finished.signal() }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw Failure.launch }
        try process.run()
        // A stopped peer can block either end of a pipe, even mid-frame.
        let deadline = DispatchWorkItem { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        self.deadline = deadline
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: deadline)
    }

    func stop() {
        defer { deadline?.cancel() }
        try? input.fileHandleForWriting.close()
        if finished.wait(timeout: .now() + 2) != .success {
            if process.isRunning { process.terminate() }
            if finished.wait(timeout: .now() + 1) != .success, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            XCTFail("The WebRTC fixture did not stop on EOF.")
        } else {
            XCTAssertEqual(process.terminationStatus, 0)
        }
    }

    func send(_ type: Unicode.Scalar, _ bytes: Data) throws {
        guard bytes.count <= RemoteViewAccessUnit.limit else { throw Failure.record }
        var size = UInt32(bytes.count).bigEndian
        var request = Data([UInt8(ascii: type)])
        withUnsafeBytes(of: &size) { request.append(contentsOf: $0) }
        request.append(bytes)
        try input.fileHandleForWriting.write(contentsOf: request)
    }

    private func read(_ size: Int) throws -> Data {
        var answer = Data()
        let reader = output.fileHandleForReading
        while answer.count < size {
            guard let chunk = try reader.read(upToCount: size - answer.count), !chunk.isEmpty else { throw Failure.record }
            answer.append(chunk)
        }
        return answer
    }

    @discardableResult
    func receive(_ type: Unicode.Scalar, size: Int) throws -> Data {
        try receive(type, sizes: size...size)
    }

    func receive(_ type: Unicode.Scalar, sizes: ClosedRange<Int>) throws -> Data {
        let header = try read(5)
        let size = header[1...4].reduce(0, { $0 << 8 | Int($1) })
        guard header[0] == UInt8(ascii: type), sizes.contains(size),
              size <= RemoteViewAccessUnit.limit + 8192 + 8 else { throw Failure.record }
        return try read(size)
    }
}
#endif
