// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Darwin
import Foundation

/// A short-lived, same-user channel for the local service. Every connection carries one
/// request. The caller and all routing metadata remain untrusted until the phone's proof.
@available(macOS 26, *)
package final class PhoneSocket {
    package typealias Receive = @MainActor @Sendable (PhoneEnvelope) async throws -> Data
    private enum Failure: Error { case unavailable, invalid, disconnected }
    private let source: DispatchSourceRead
    private static let clock = ContinuousClock()

    package init(home: URL, receive: @escaping Receive) throws {
        let path = try Self.socketPath(home)
        let listener = try Self.descriptor()
        let endpoint: Endpoint
        do {
            endpoint = try Endpoint.bind(listener, path: path)
        } catch {
            close(listener)
            throw error
        }
        let queue = DispatchQueue(label: "town.vapor.browser.iphone")
        let slots = DispatchSemaphore(value: 4)
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setEventHandler {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            guard slots.wait(timeout: .now()) == .success else { close(fd); return }
            let deadline = Self.clock.now.advanced(by: .seconds(4))
            DispatchQueue.global(qos: .userInitiated).async {
                defer { close(fd); slots.signal() }
                try? Self.exchange(fd, deadline: deadline, receive: receive)
            }
        }
        source.setCancelHandler {
            close(listener)
            endpoint.removeIfOwned()
        }
        source.resume()
    }

    deinit { source.cancel() }

    static func socketPath(_ home: URL) throws -> String {
        var root = home
        for component in [".config", "vapor"] {
            root.appendPathComponent(component, isDirectory: true)
            let path = root.path
            guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw Failure.unavailable }
            var info = stat()
            guard lstat(path, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
                  info.st_mode & 0o022 == 0 else { throw Failure.unavailable }
        }
        return root.appendingPathComponent("browser-view.sock").path
    }

    private static func configure(_ fd: Int32) throws {
        var yes: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0
        else { throw Failure.unavailable }
    }

    private static func descriptor() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.unavailable }
        do { try configure(fd); return fd } catch { close(fd); throw error }
    }

    private struct Endpoint: Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t

        init?(_ path: String) throws {
            var info = stat()
            if lstat(path, &info) != 0 {
                guard errno == ENOENT else { throw Failure.unavailable }
                return nil
            }
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid(), info.st_nlink == 1 else {
                throw Failure.unavailable
            }
            self.path = path
            device = info.st_dev
            inode = info.st_ino
        }

        func removeIfOwned() {
            guard let current = try? Endpoint(path), current.device == device, current.inode == inode else { return }
            unlink(path)
        }

        static func bind(_ fd: Int32, path: String) throws -> Endpoint {
            var address = sockaddr_un()
            let name = path.utf8CString
            guard name.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.unavailable }
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &address.sun_path) { buf in name.withUnsafeBytes { buf.copyBytes(from: $0) } }
            let length = socklen_t(address.sun_len)
            // Serialize stale-socket recovery with other Browser processes during startup.
            let parent = open(URL(fileURLWithPath: path).deletingLastPathComponent().path,
                              O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parent >= 0 else { throw Failure.unavailable }
            defer { close(parent) }
            guard flock(parent, LOCK_EX | LOCK_NB) == 0 else { throw Failure.unavailable }
            return try withUnsafePointer(to: &address) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { destination in
                    if let existing = try Endpoint(path) {
                        let test = try PhoneSocket.descriptor()
                        defer { close(test) }
                        guard connect(test, destination, length) < 0, errno == ECONNREFUSED else { throw Failure.unavailable }
                        existing.removeIfOwned()
                    }
                    guard Darwin.bind(fd, destination, length) == 0, let endpoint = try Endpoint(path) else {
                        throw Failure.unavailable
                    }
                    guard fchmodat(parent, "browser-view.sock", 0o600, AT_SYMLINK_NOFOLLOW) == 0,
                          listen(fd, 4) == 0 else {
                        endpoint.removeIfOwned()
                        throw Failure.unavailable
                    }
                    return endpoint
                }
            }
        }
    }

    private static func exchange(_ fd: Int32, deadline: ContinuousClock.Instant, receive: @escaping Receive) throws {
        try configure(fd)
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { throw Failure.disconnected }
        var header = [UInt8](repeating: 0, count: 4)
        try header.withUnsafeMutableBytes { try transfer(fd, $0, sending: false, deadline: deadline) }
        let count = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...PhoneEnvelope.maxLength).contains(count) else { throw Failure.invalid }
        var body = Data(count: count)
        try body.withUnsafeMutableBytes { try transfer(fd, $0, sending: false, deadline: deadline) }
        let request = try PhoneEnvelope(body)
        let pending = PendingReply()
        let task = Task { @MainActor in
            guard !Task.isCancelled, clock.now < deadline else { pending.finish(nil); return }
            pending.finish(try? await receive(request))
        }
        defer { task.cancel() }
        guard let reply = pending.wait(until: deadline), (1...PhoneEnvelope.maxReply).contains(reply.count)
        else { throw Failure.disconnected }
        var framed = withUnsafeBytes(of: UInt32(reply.count).bigEndian) { Data($0) }
        framed.append(reply)
        try framed.withUnsafeMutableBytes { try transfer(fd, $0, sending: true, deadline: deadline) }
    }

    /// A bounded worker waits for MainActor. Nothing on MainActor waits for the socket.
    private final class PendingReply: @unchecked Sendable {
        private let ready = DispatchSemaphore(value: 0)
        private var value: Data?
        func finish(_ bytes: Data?) { value = bytes; ready.signal() }
        func wait(until deadline: ContinuousClock.Instant) -> Data? {
            guard ready.wait(timeout: .now() + .milliseconds(PhoneSocket.remaining(deadline))) == .success else { return nil }
            return value
        }
    }

    private static func remaining(_ deadline: ContinuousClock.Instant) -> Int {
        let delta = clock.now.duration(to: deadline).components
        return max(0, Int(delta.seconds * 1_000 + delta.attoseconds / 1_000_000_000_000_000))
    }

    private static func transfer(_ fd: Int32, _ buffer: UnsafeMutableRawBufferPointer,
                                 sending: Bool, deadline: ContinuousClock.Instant) throws {
        guard let base = buffer.baseAddress else { throw Failure.invalid }
        var descriptor = pollfd(fd: fd, events: Int16(sending ? POLLOUT : POLLIN), revents: 0)
        var offset = 0
        while offset < buffer.count {
            guard clock.now < deadline else { throw Failure.disconnected }
            let ready = poll(&descriptor, 1, Int32(remaining(deadline)))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0, descriptor.revents & descriptor.events != 0 else { throw Failure.disconnected }
            let n = sending
                ? Darwin.write(fd, base + offset, buffer.count - offset)
                : Darwin.read(fd, base + offset, buffer.count - offset)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { throw Failure.disconnected }
            offset += n
        }
    }
}
#endif
