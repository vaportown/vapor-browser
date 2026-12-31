// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Darwin
import Foundation
import VaporBrowserCore

/// Vapor uses the login ID as a browser profile unless a shared slot names its own store.
/// A login can narrow the list of saved names. It never creates a profile or changes a store.
@MainActor
package struct SystemProfiles {
    private let file: URL

    package init() {
        let path = ProcessInfo.processInfo.environment["HOME"]
        if let path, path.hasPrefix("/") {
            self.init(home: URL(fileURLWithPath: path, isDirectory: true))
        } else {
            self.init(home: FileManager.default.homeDirectoryForCurrentUser)
        }
    }

    package init(home: URL) {
        file = home.appendingPathComponent(".config/vapor/pool.json")
    }

    private struct Pool: Decodable {
        let accounts: [Login]

        struct Login: Decodable {
            let id: String
            let facets: Facets?

            var profile: String {
                if let name = facets?.slot?.browserProfile?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty { return name }
                return id
            }
        }

        struct Facets: Decodable {
            let slot: Slot?
            enum CodingKeys: String, CodingKey { case slot = "vapor-exclusive-slot" }
        }

        struct Slot: Decodable {
            let browserProfile: String?
            enum CodingKeys: String, CodingKey { case browserProfile = "browser_profile" }
        }
    }

    /// A missing or incomplete file cannot establish that a person removed a login.
    private func registered() -> Set<String>? {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size > 0, info.st_size <= 8 * 1024 * 1024,
              let bytes = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                .read(upToCount: Int(info.st_size) + 1),
              bytes.count == info.st_size,
              let pool = try? JSONDecoder().decode(Pool.self, from: bytes),
              pool.accounts.allSatisfy({ !$0.id.isEmpty }) else { return nil }
        return Set(pool.accounts.map(\.profile))
    }

    package static func isSystem(_ name: String) -> Bool {
        BrowserWorkspace.Profile.named(name).provider != nil
    }

    package func visible(_ saved: Set<String>, open: Set<String>) -> [String] {
        let names = saved.union(open).filter { !StoreId.isEphemeralProfile($0) }
        let inactive = names.subtracting(open).filter { Self.isSystem($0) }
        guard !inactive.isEmpty, let registered = registered() else { return names.sorted() }
        let retired = inactive.subtracting(registered)
        return names.subtracting(retired).sorted()
    }

    /// Vapor saves by atomic replacement. Watch the enclosing folder so the next save
    /// reaches the same window even after the login file changes its inode.
    package func observe(_ change: @escaping @MainActor @Sendable () -> Void) -> DispatchSourceFileSystemObject? {
        let directory = file.deletingLastPathComponent()
        let fd = open(directory.path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { change() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }
}
