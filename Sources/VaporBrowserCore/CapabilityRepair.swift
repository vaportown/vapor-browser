// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Only a published snapshot runs. The three editable files never select the active code.
enum CapabilityRepair {
    typealias Evaluator = @Sendable (String, JSONValue) throws -> JSONValue

    static func encode<T: Encodable>(_ item: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(item)
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    // A package's runtime revision omits fixtures to keep request signatures stable.
    // The installation also depends on the tests that came with this app.
    static func fingerprint(_ package: CapabilityPackage) throws -> String {
        try digest(encode(package))
    }

    static func candidate(_ package: CapabilityPackage) throws -> CapabilityPackage {
        guard package.fixtures.count <= 256, try encode(package.fixtures).count <= CapabilityPackage.maxFixtureBytes,
              try encode(package.manifest).count <= CapabilityPackage.maxManifestBytes else {
            throw SiteCapabilityProblem("Use up to 256 fixtures within 4 MiB and a manifest within 2 MiB.")
        }
        return try CapabilityPackage(
            manifest: package.manifest, moduleSource: package.moduleSource, fixtures: package.fixtures
        )
    }

    static func grade(_ package: CapabilityPackage, using evaluate: @escaping Evaluator) throws {
        let report = try SiteCapabilityStore.grade(package: package, transformEvaluator: evaluate)
        guard report.passed else {
            let failures = report.totalFixtures - report.passedFixtures
            let detail = report.totalFixtures == 0
                ? "Provide at least one passing offline fixture."
                : "\(failures) of \(report.totalFixtures) fixtures failed. Run vapor-browser op test --dir <directory>."
            throw SiteCapabilityProblem("Cannot install '\(package.manifest.id)'. \(detail)")
        }
    }

    /// Run the candidate against the frozen cases and require a failing example on the previous projector.
    static func verify(_ package: CapabilityPackage, replacing prior: CapabilityPackage, using evaluate: @escaping Evaluator) throws {
        let manifest = prior.manifest
        guard manifest.safety == .read, package.manifest == manifest,
              try encode(package.manifest) == encode(manifest) else {
            throw SiteCapabilityProblem("Repair only the projector for a bundled read. Keep manifest.json unchanged.")
        }
        guard package.revisionDigest != prior.revisionDigest,
              package.fixtures.count > prior.fixtures.count,
              try encode(Array(package.fixtures.prefix(prior.fixtures.count))) == encode(prior.fixtures),
              Set(package.fixtures.map(\.name)).count == package.fixtures.count else {
            throw SiteCapabilityProblem("Keep the original fixtures in order. Append a named regression case for the changed projector.")
        }
        let added = Array(package.fixtures.dropFirst(prior.fixtures.count))
        for fixture in added { try SiteCapabilityStore.validateRepairFixture(fixture, for: manifest) }

        let control = try CapabilityPackage(manifest: manifest, moduleSource: prior.moduleSource, fixtures: added)
        let grades = try SiteCapabilityStore.grade(packages: [prior, control, package], transformEvaluator: evaluate)
        guard grades[0].passed else {
            throw SiteCapabilityProblem("The current projector needs a passing offline test suite before repair.")
        }
        guard grades[2].passed else {
            throw SiteCapabilityProblem("The repair failed its offline fixtures. Run vapor-browser op test --dir <directory>.")
        }
        guard !grades[1].passed else {
            throw SiteCapabilityProblem("Add a regression case that fails with the current projector and passes with the repair.")
        }
    }

    enum Selection: Codable {
        case personal(package: CapabilityPackage)
        case repaired(package: CapabilityPackage, bundled: String)
        case restored(id: CapabilityId)
    }

    struct Snapshot: Codable {
        let format: Int
        let selection: Selection
        let checksum: String

        init(_ selection: Selection) throws {
            self.format = 1
            self.selection = selection
            self.checksum = try CapabilityRepair.digest(CapabilityRepair.encode(selection))
        }
    }

    enum LocalState {
        case none
        case active(CapabilityPackage)
        case blocked(String, String)

        func package(id: CapabilityId, bundled: CapabilityPackage?) throws -> CapabilityPackage? {
            switch self {
            case .none: return nil
            case .active(let package): return package
            case .blocked(let reason, let key):
                let recovery = bundled == nil
                    ? "Review the files and run vapor-browser op install --dir <directory>."
                    : "Run vapor-browser op restore \(id) --base \(key)"
                throw SiteCapabilityProblem("Cannot load '\(id)'. \(reason) \(recovery)")
            }
        }
    }

    /// The checksum detects interrupted or edited files. Reapply the trust policy on first use in every process.
    static func state(
        in directory: CapabilityDirectory, bundled: CapabilityPackage?,
        verified: inout [CapabilityId: String], using evaluate: @escaping Evaluator
    ) throws -> LocalState {
        let id = directory.id
        let baseline = try bundled.map(fingerprint)
        func blocked(_ reason: String, _ marker: String) -> LocalState {
            // A restore command applies to one package and one version of the app's fixtures.
            let target = "restore:\(id):\(baseline ?? "personal"):\(marker)"
            return .blocked(reason, digest(Data(target.utf8)))
        }
        guard let data = try directory.read(CapabilityDirectory.active) else {
            if try directory.contains("manifest.json") {
                return blocked("The local files predate package verification.", "legacy")
            }
            return .none
        }
        let key = digest(data)
        let invalid = blocked("The saved package failed verification.", key)
        guard let saved = try? JSONDecoder().decode(Snapshot.self, from: data),
              saved.format == 1, try digest(encode(saved.selection)) == saved.checksum else { return invalid }
        do {
            let active: CapabilityPackage
            switch saved.selection {
            case .restored(let restoredID):
                return restoredID == id ? .none : invalid
            case .personal(let package):
                guard bundled == nil, package.manifest.id == id, try candidate(package) == package else { return invalid }
                if verified[id] != key { try grade(package, using: evaluate) }
                active = package
            case .repaired(let package, let base):
                guard let bundled, package.manifest.id == id, try candidate(package) == package else { return invalid }
                guard base == baseline else {
                    return blocked("The bundled operation or its fixtures changed.", key)
                }
                if verified[id] != key { try verify(package, replacing: bundled, using: evaluate) }
                active = package
            }
            verified[id] = key
            return .active(active)
        } catch is SiteCapabilityProblem {
            return invalid
        }
    }
}

/// Each writer holds the package directory lock from its revision check through the atomic rename.
/// Readers open one private snapshot, so a stopped writer leaves either the old or the new package.
final class CapabilityDirectory {
    static let active = ".active.json"
    private static let limit = 8 * 1024 * 1024
    let id: CapabilityId
    private let directory: Int32

    init?(root: URL, id: CapabilityId, writing: Bool) throws {
        let parent = root.deletingLastPathComponent()
        if writing {
            try FileManager.default.createDirectory(
                at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(parent.path, flags)
        defer { if fd >= 0 { close(fd) } }
        if fd < 0, errno == ENOENT, !writing { return nil }
        guard fd >= 0 else { throw Self.invalid() }
        for name in [root.lastPathComponent, id.domain, id.rawValue] {
            if writing, mkdirat(fd, name, 0o700) != 0, errno != EEXIST { throw Self.invalid() }
            let next = openat(fd, name, flags)
            if next < 0, errno == ENOENT, !writing { return nil }
            guard next >= 0 else { throw Self.invalid() }
            close(fd)
            fd = next
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { throw Self.invalid() }
        }
        if writing, flock(fd, LOCK_EX | LOCK_NB) != 0 {
            throw SiteCapabilityProblem("Another process is updating '\(id)'. Inspect the active revision before trying again.")
        }
        self.id = id
        self.directory = fd
        fd = -1
    }

    deinit { close(directory) }

    static func invalid() -> SiteCapabilityProblem {
        SiteCapabilityProblem("Cannot access the local package. Check file ownership, permissions, size, and links.")
    }

    func contains(_ name: String) throws -> Bool {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        guard errno == ENOENT else { throw Self.invalid() }
        return false
    }

    func read(_ name: String) throws -> Data? {
        let fd = openat(directory, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw Self.invalid() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              name != Self.active || info.st_mode & 0o077 == 0,
              info.st_size <= Self.limit else { throw Self.invalid() }
        var data = Data()
        while data.count <= Self.limit {
            let part = try handle.read(upToCount: Self.limit + 1 - data.count) ?? Data()
            if part.isEmpty { break }
            data.append(part)
        }
        guard data.count <= Self.limit else { throw Self.invalid() }
        return data
    }

    /// Keep edits in a personal workspace. Publishing only changes the snapshot used for execution.
    func publish(_ selection: CapabilityRepair.Selection, previous: CapabilityPackage? = nil) throws -> String {
        let data = try CapabilityRepair.encode(CapabilityRepair.Snapshot(selection))
        guard data.count <= Self.limit else { throw Self.invalid() }
        if case .personal(let package) = selection {
            func save(_ bytes: Data, _ name: String, replacing original: Data?) throws {
                let current = try read(name)
                if current == nil || current == original && current != bytes {
                    try write(bytes, as: name)
                }
            }
            try save(CapabilityRepair.encode(package.manifest), "manifest.json",
                     replacing: previous.map { try CapabilityRepair.encode($0.manifest) })
            try save(Data(package.moduleSource.utf8), "project.js",
                     replacing: previous.map { Data($0.moduleSource.utf8) })
            try save(CapabilityRepair.encode(package.fixtures), "fixtures.json",
                     replacing: previous.map { try CapabilityRepair.encode($0.fixtures) })
        }
        try write(data, as: Self.active)
        return CapabilityRepair.digest(data)
    }

    private func write(_ data: Data, as name: String) throws {
        let temporary = ".package-" + UUID().uuidString
        let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.invalid() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            try? handle.close()
            unlinkat(directory, temporary, 0)
        }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard renameat(directory, temporary, directory, name) == 0, fsync(directory) == 0 else {
            throw SiteCapabilityProblem("Cannot publish '\(id)'. Inspect the active revision before trying again.")
        }
    }
}
