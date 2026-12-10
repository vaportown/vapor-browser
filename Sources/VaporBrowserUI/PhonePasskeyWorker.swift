// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore

package enum PhonePasskeyReply: Sendable {
    case registration(authenticatorData: String, publicKey: String)
    case assertion(id: String, authenticatorData: String, signature: String, userHandle: String?)
}

@MainActor
enum PhonePasskeyWorker {
    private enum Stage { case awaitingCode, awaitingConnection, awaitingApproval, awaitingResult }

    private struct Frame: Decodable {
        enum Kind: String, Decodable { case qr, connected, awaitingApproval, registration, assertion, error }
        let event: Kind
        let url: String?
        let id: String?
        let authenticatorData: String?
        let publicKey: String?
        let signature: String?
        let userHandle: String?
        let code: String?
    }

    static func bundledExecutable(_ bundle: Bundle = .main) -> URL? {
        guard bundle.bundleURL.pathExtension == "app", let parent = bundle.executableURL?.deletingLastPathComponent() else { return nil }
        let helper = parent.appendingPathComponent("vapor-phone-passkey")
        return FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil
    }

    static func exchange(
        _ request: PhonePasskeyRequest, status: @MainActor (WindowPhonePasskeys.Status) throws -> Void
    ) async throws -> PhonePasskeyReply {
        guard let executable = bundledExecutable() else { throw unavailable }
        return try await exchange(request, executable: executable, status: status)
    }

    static func exchange(
        _ request: PhonePasskeyRequest, executable: URL, status: @MainActor (WindowPhonePasskeys.Status) throws -> Void
    ) async throws -> PhonePasskeyReply {
        var payload = try JSONEncoder().encode(request)
        payload.append(10)
        guard payload.count <= 32_768 else { throw PasskeyError.type("The site sent too much passkey data.") }
        try Task.checkCancellation()

        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = [:]
        // A failed launch or an early worker exit must not signal the browser process.
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw unavailable }

        let (chunks, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(16))
        reader.readabilityHandler = { handle in
            let bytes = handle.availableData
            if bytes.isEmpty { continuation.finish() }
            else if case .dropped = continuation.yield(bytes) { continuation.finish() }
        }
        defer {
            // EOF revokes the worker's lease, including a scan or a tunnel waiting for the phone.
            try? writer.close()
            reader.readabilityHandler = nil
            continuation.finish()
        }
        do {
            try process.run()
            try writer.write(contentsOf: payload)
        } catch { throw unavailable }

        let decoder = JSONDecoder()
        var buffer = Data()
        var stage = Stage.awaitingCode
        for await chunk in chunks {
            try Task.checkCancellation()
            buffer.append(chunk)
            guard buffer.count <= 49_152 else { throw unavailable }
            while let end = buffer.firstIndex(of: 10) {
                guard let frame = try? decoder.decode(Frame.self, from: buffer[..<end]) else { throw unavailable }
                buffer.removeSubrange(...end)
                switch frame.event {
                case .qr:
                    guard stage == .awaitingCode, let url = frame.url else { throw unavailable }
                    try status(.qr(url))
                    stage = .awaitingConnection
                case .connected:
                    guard stage == .awaitingConnection else { throw unavailable }
                    try status(.connected)
                    stage = .awaitingApproval
                case .awaitingApproval:
                    guard stage == .awaitingApproval else { throw unavailable }
                    try status(.awaitingApproval)
                    stage = .awaitingResult
                case .registration:
                    guard stage == .awaitingResult, request.operation == .create,
                          let data = frame.authenticatorData, let publicKey = frame.publicKey else { throw unavailable }
                    return .registration(authenticatorData: data, publicKey: publicKey)
                case .assertion:
                    guard stage == .awaitingResult, request.operation == .get,
                          let id = frame.id, let data = frame.authenticatorData, let signature = frame.signature else { throw unavailable }
                    return .assertion(id: id, authenticatorData: data, signature: signature, userHandle: frame.userHandle)
                case .error:
                    throw failure(frame.code)
                }
            }
        }
        try Task.checkCancellation()
        throw unavailable
    }

    private static var unavailable: PasskeyError {
        .notAllowed("The phone passkey request could not be completed. Try again from the site.", notice: .phoneUnavailable)
    }

    private static func failure(_ code: String?) -> PasskeyError {
        switch code {
        case "bluetoothPermission":
            return .notAllowed("Allow Vapor Browser to use Bluetooth in System Settings, then try again.", notice: .phoneBluetooth)
        case "bluetoothUnavailable":
            return .notAllowed("Turn on Bluetooth on this Mac and your phone, then try again.", notice: .phoneBluetooth)
        case "credentialExcluded":
            return .invalidState("This phone already has a passkey for this account.")
        case "noCredential":
            return .notAllowed("The phone has no passkey that matches this request.", notice: .phoneUnavailable)
        case "relayFailed":
            return .notAllowed("Vapor Browser could not connect to the phone. Check the network on both devices and try again.", notice: .phoneUnavailable)
        case "phoneDisconnected":
            return .notAllowed("The connection closed before the phone responded. Try again with the phone nearby.", notice: .phoneUnavailable)
        case "phoneRejected":
            return .notAllowed("The phone could not complete the passkey request. Try again from the site.", notice: .phoneUnavailable)
        case "invalidResponse":
            return .notAllowed("The phone returned an invalid passkey response.", notice: .phoneUnavailable)
        case "timedOut":
            return .notAllowed("The phone passkey request timed out. Try again from the site.", notice: .phoneUnavailable)
        default:
            return unavailable
        }
    }
}
