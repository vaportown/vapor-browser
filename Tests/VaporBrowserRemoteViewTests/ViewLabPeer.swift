// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import Foundation
import XCTest
@testable import VaporBrowserRemoteView

/// Only the two kinds of input used by the synthetic page. A pointer
/// carries the geometry epoch of the frame the viewer received.
enum ViewLabInput: Codable {
    case pointer(CGPoint, down: Bool, epoch: UInt64)
    case text(String)

    var message: RemoteViewInputMessage {
        switch self {
        case let .pointer(point, down, epoch):
            .pointer(x: point.x, y: point.y, button: 0, modifiers: [],
                     phase: down ? .down : .up, clickCount: 1, epoch: epoch)
        case let .text(value): .text(value)
        }
    }
}

/// Optional cross-repository fixture. The Rust example runs both WebRTC
/// peers on a simulated link and replies with the receiving peer's bytes.
final class ViewLabPeer {
    private enum Failure: Error { case launch, record, changedBinding }
    private enum Binding { case disabled, connected(ViewLabFingerprints), refused }
    private var binding = Binding.disabled
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let finished = DispatchSemaphore(value: 0)
    private var deadline: DispatchWorkItem?

    static func fromEnvironment() throws -> ViewLabPeer? {
        let environment = ProcessInfo.processInfo.environment
        let requested = environment["VAPOR_VIEW_LAB_BINDING"]
        guard requested == nil || requested == "1" else { throw Failure.launch }
        guard let path = environment["VAPOR_VIEW_LAB_BRIDGE"] else {
            guard requested == nil else { throw Failure.launch }
            return nil
        }
        guard path.hasPrefix("/"), path.hasSuffix("/view_lab"), FileManager.default.isExecutableFile(atPath: path)
        else { throw Failure.launch }
        let peer = ViewLabPeer()
        peer.process.executableURL = URL(fileURLWithPath: path)
        peer.process.environment = [:]
        peer.process.standardInput = peer.input
        peer.process.standardOutput = peer.output
        peer.process.terminationHandler = { [finished = peer.finished] _ in finished.signal() }
        guard fcntl(peer.input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw Failure.launch }
        try peer.process.run()
        // A stopped peer can block either end of a pipe, even mid-frame.
        let deadline = DispatchWorkItem { [process = peer.process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        peer.deadline = deadline
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: deadline)
        do {
            try peer.receive("R", size: 0)
            if requested == "1" { peer.binding = .connected(try peer.fingerprints()) }
            return peer
        } catch {
            peer.stop()
            throw error
        }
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

    private func send(_ type: Unicode.Scalar, _ bytes: Data) throws {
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
    private func receive(_ type: Unicode.Scalar, size: Int) throws -> Data {
        let header = try read(5)
        guard header[0] == UInt8(ascii: type), header[1...4].reduce(0, { $0 << 8 | Int($1) }) == size
        else { throw Failure.record }
        return try read(size)
    }

    /// Only the digest pair leaves the simulator. An older helper cannot
    /// satisfy an explicit request for the bound exercise.
    private func fingerprints() throws -> ViewLabFingerprints {
        try send("B", Data())
        return try ViewLabFingerprints(receive("B", size: 64))
    }

    /// A failed query ends this exercise, even if a later reply would match.
    @discardableResult
    func checkedBinding() throws -> ViewLabFingerprints? {
        switch binding {
        case .disabled: return nil
        case .refused: throw Failure.changedBinding
        case let .connected(expected):
            binding = .refused
            let connected = try fingerprints()
            guard connected == expected else { throw Failure.changedBinding }
            binding = .connected(expected)
            return connected
        }
    }

    private func exchange(_ tag: Unicode.Scalar, _ bytes: Data) throws -> Data {
        try checkedBinding()
        try send(tag, bytes)
        let delivered = try receive(tag, size: bytes.count)
        try checkedBinding()
        return delivered
    }

    func frame(_ bytes: Data) throws -> Data {
        try exchange("F", bytes)
    }

    func input(_ event: ViewLabInput) throws -> RemoteViewInputMessage {
        let bytes = try JSONEncoder().encode(event)
        guard bytes.count <= 12 * 1024 else { throw Failure.record }
        let received = try exchange("I", bytes)
        guard received == bytes else { throw Failure.record }
        return try JSONDecoder().decode(ViewLabInput.self, from: received).message
    }

    func checkDisconnect(frame: Data) throws {
        let bound = try checkedBinding() != nil
        binding = .refused
        try send("D", Data())
        try receive("D", size: 0)
        if bound {
            try send("B", Data())
            try receive("X", size: 0)
        }
        try send("I", JSONEncoder().encode(ViewLabInput.text("late")))
        try receive("X", size: 0)
        try send("F", frame)
        try receive("X", size: 0)
    }
}
#endif
