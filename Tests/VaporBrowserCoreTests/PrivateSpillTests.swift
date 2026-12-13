// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
@testable import VaporBrowserCore
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class PrivateSpillTests: XCTestCase {
    private let files = FileManager.default

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        try body(root)
    }

    private func attributes(_ url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        return info
    }

    private func expectPreview(_ directory: URL, file: StaticString = #filePath, line: UInt = #line) {
        let result = ToolOutputCap.cap("fixture text", maxBytes: 5, previewBytes: 4, spillDirectory: directory)
        XCTAssertFalse(result.spilled, file: file, line: line)
        XCTAssertNil(result.spillPath, file: file, line: line)
        XCTAssertTrue(result.text.hasPrefix("fixt\n\n["), file: file, line: line)
        XCTAssertFalse(result.text.contains("fixture text"), file: file, line: line)
    }

    func testDistinctPrivateFilesKeepBothPayloads() throws {
        try withDirectory { root in
            let directory = root.appendingPathComponent("nested/outputs", isDirectory: true)
            var saved = [String: String]()
            for text in ["first result", "second result"] {
                let result = ToolOutputCap.cap(text, maxBytes: 4, spillDirectory: directory)
                let path = try XCTUnwrap(result.spillPath)
                let info = try attributes(URL(fileURLWithPath: path))
                XCTAssertEqual(info.st_uid, geteuid())
                XCTAssertEqual(info.st_mode & 0o7777, 0o600)
                XCTAssertEqual(info.st_nlink, 1)
                saved[path] = text
            }
            let info = try attributes(directory)
            XCTAssertEqual(info.st_mode & 0o7777, 0o700)
            XCTAssertEqual(info.st_uid, geteuid())
            XCTAssertEqual(saved.count, 2)
            for (path, text) in saved {
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data(text.utf8))
            }
        }
    }

    func testLinkedDirectoryAndLinkedParentNeverReceiveDataOrPermissionChanges() throws {
        try withDirectory { root in
            let target = root.appendingPathComponent("target", isDirectory: true)
            try files.createDirectory(at: target, withIntermediateDirectories: false)
            try files.setAttributes([.posixPermissions: 0o750], ofItemAtPath: target.path)
            let link = root.appendingPathComponent("link", isDirectory: true)
            try files.createSymbolicLink(at: link, withDestinationURL: target)
            expectPreview(link)
            expectPreview(link.appendingPathComponent("nested", isDirectory: true))
            XCTAssertEqual(try attributes(target).st_mode & 0o7777, 0o750)
            XCTAssertEqual(try files.contentsOfDirectory(atPath: target.path), [])
        }
    }

    func testRefusePublicOrUnusableDirectoryWithoutRepairingIt() throws {
        try withDirectory { root in
            let directory = root.appendingPathComponent("outputs")
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            for mode: mode_t in [0o750, 0o777, 0o500] {
                try files.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: directory.path)
                expectPreview(directory)
                XCTAssertEqual(try attributes(directory).st_mode & 0o7777, mode)
                XCTAssertEqual(try files.contentsOfDirectory(atPath: directory.path), [])
            }
            let file = root.appendingPathComponent("file")
            try Data("keep".utf8).write(to: file)
            expectPreview(file)
            XCTAssertEqual(try Data(contentsOf: file), Data("keep".utf8))
        }
    }

    func testRefusesAnotherOwnerEvenWhenPermissionsMatch() throws {
        try withDirectory { root in
            var info = try attributes(root)
            XCTAssertTrue(ToolOutputCap.isPrivateSpillDirectory(info))
            info.st_uid ^= 1
            XCTAssertFalse(ToolOutputCap.isPrivateSpillDirectory(info))
        }
    }

    func testSwappedFileCannotBeReportedOrDeleted() throws {
        try withDirectory { root in
            for interrupt in [false, true] {
                let url = root.appendingPathComponent("result-\(interrupt)")
                let moved = root.appendingPathComponent("moved-\(interrupt)")
                XCTAssertThrowsError(try ToolOutputCap.withSpillFile(at: url) { handle in
                    try handle.write(contentsOf: Data("partial".utf8))
                    try files.moveItem(at: url, to: moved)
                    try Data("replacement".utf8).write(to: url)
                    if interrupt { throw CocoaError(.fileWriteOutOfSpace) }
                })
                XCTAssertEqual(try Data(contentsOf: url), Data("replacement".utf8))
                XCTAssertEqual(try Data(contentsOf: moved), Data("partial".utf8))
            }
        }
    }

    func testReplacedParentCannotSupplyASuccessfulPath() throws {
        try withDirectory { root in
            let directory = root.appendingPathComponent("spills", isDirectory: true)
            let url = directory.appendingPathComponent("result")
            XCTAssertThrowsError(try ToolOutputCap.withSpillFile(at: url) { handle in
                try handle.write(contentsOf: Data("partial".utf8))
                try files.moveItem(at: directory, to: root.appendingPathComponent("moved"))
                try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
                try Data("replacement".utf8).write(to: url)
            })
            XCTAssertEqual(try Data(contentsOf: url), Data("replacement".utf8))
        }
    }

    #if canImport(Darwin)
    func testRefuseDirectoryWithInheritedACLBeforeSavingOutput() throws {
        try withDirectory { root in
            let directory = root.appendingPathComponent("spills", isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            let change = Process()
            change.executableURL = URL(fileURLWithPath: "/bin/chmod")
            change.arguments = ["+a", "everyone allow read,execute,readattr,file_inherit,directory_inherit", directory.path]
            try change.run()
            change.waitUntilExit()
            XCTAssertEqual(change.terminationStatus, 0)
            XCTAssertEqual(try attributes(directory).st_mode & 0o7777, 0o700)
            expectPreview(directory)
            XCTAssertEqual(try files.contentsOfDirectory(atPath: directory.path), [])
        }
    }
    #endif

    func testCollisionAndInterruptedWriteLeaveOnlyTheOriginalFile() throws {
        try withDirectory { root in
            let existing = root.appendingPathComponent("existing.txt")
            try Data("keep".utf8).write(to: existing)
            XCTAssertThrowsError(try ToolOutputCap.withSpillFile(at: existing) { _ in
                XCTFail("Opened an existing file for writing")
            })
            let output = root.appendingPathComponent("output.txt")
            XCTAssertThrowsError(try ToolOutputCap.withSpillFile(at: output) { handle in
                try handle.write(contentsOf: Data("partial".utf8))
                throw CocoaError(.fileWriteOutOfSpace)
            })
            XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), ["existing.txt"])
            XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
        }
    }
}
