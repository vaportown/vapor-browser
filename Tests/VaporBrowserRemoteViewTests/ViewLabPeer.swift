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
    private let pipe: ViewLabPipe

    private init(_ pipe: ViewLabPipe) { self.pipe = pipe }

    static func fromEnvironment() throws -> ViewLabPeer? {
        let environment = ProcessInfo.processInfo.environment
        let requested = environment["VAPOR_VIEW_LAB_BINDING"]
        guard requested == nil || requested == "1" else { throw Failure.launch }
        guard let path = environment["VAPOR_VIEW_LAB_BRIDGE"] else {
            guard requested == nil else { throw Failure.launch }
            return nil
        }
        let peer = try ViewLabPeer(ViewLabPipe(path: path, name: "view_lab"))
        do {
            try peer.pipe.receive("R", size: 0)
            if requested == "1" { peer.binding = .connected(try peer.fingerprints()) }
            return peer
        } catch {
            peer.stop()
            throw error
        }
    }

    func stop() { pipe.stop() }

    /// Only the digest pair leaves the simulator. An older helper cannot
    /// satisfy an explicit request for the bound exercise.
    private func fingerprints() throws -> ViewLabFingerprints {
        try pipe.send("B", Data())
        return try ViewLabFingerprints(pipe.receive("B", size: 64))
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
        try pipe.send(tag, bytes)
        let delivered = try pipe.receive(tag, size: bytes.count)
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
        try pipe.send("D", Data())
        try pipe.receive("D", size: 0)
        if bound {
            try pipe.send("B", Data())
            try pipe.receive("X", size: 0)
        }
        try pipe.send("I", JSONEncoder().encode(ViewLabInput.text("late")))
        try pipe.receive("X", size: 0)
        try pipe.send("F", frame)
        try pipe.receive("X", size: 0)
    }
}
#endif
