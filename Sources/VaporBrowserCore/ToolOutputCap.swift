// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Outcome of applying `ToolOutputCap` to a text payload.
public struct ToolOutputCapResult: Equatable, Sendable {
    /// Either the original payload unchanged (when within the byte cap), or a UTF-8-safe
    /// bounded preview followed by spill metadata.
    public let text: String
    /// `true` when the payload exceeded the cap and was written to disk at `spillPath`.
    public let spilled: Bool
    /// UTF-8 byte count of the original un-truncated payload.
    public let totalBytes: Int
    /// Path to the private temporary file holding the full payload, or `nil` if not spilled.
    public let spillPath: String?

    public init(text: String, spilled: Bool, totalBytes: Int, spillPath: String?) {
        self.text = text
        self.spilled = spilled
        self.totalBytes = totalBytes
        self.spillPath = spillPath
    }
}

/// Caps single snapshot and log tool outputs returned to coding agents (256 KiB default)
/// and spills oversized payloads to a private temporary file on the client machine.
public enum ToolOutputCap {
    /// Default inline byte cap: 256 KiB (262,144 bytes).
    public static let defaultMaxBytes: Int = 256 * 1024

    /// Default bounded preview size included inline when a payload spills to disk: 16 KiB.
    public static let defaultPreviewBytes: Int = 16 * 1024

    /// MCP tool names whose text responses are capped and spilled when oversized.
    public static let cappedMcpTools: Set<String> = [
        "browser_snapshot",
        "browser_logs",
    ]

    /// Default private temporary directory for spilled tool payloads.
    public static func defaultSpillDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("vapor-browser-output", isDirectory: true)
    }

    /// Returns a valid UTF-8 prefix of `text` whose UTF-8 encoding is at most `maxBytes` bytes,
    /// without splitting multi-byte UTF-8 sequences or grapheme clusters.
    public static func utf8SafePrefix(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let utf8 = text.utf8
        if utf8.count <= maxBytes {
            return text
        }

        var usedBytes = 0
        var endIndex = text.startIndex
        while endIndex < text.endIndex {
            let nextIndex = text.index(after: endIndex)
            let charBytes = utf8.distance(from: endIndex, to: nextIndex)
            if usedBytes + charBytes > maxBytes {
                break
            }
            usedBytes += charBytes
            endIndex = nextIndex
        }
        return String(text[..<endIndex])
    }

    /// Returns `text` unchanged when `text.utf8.count <= maxBytes`.
    /// When `text.utf8.count > maxBytes`, writes the full UTF-8 payload to a private temporary file
    /// and returns a bounded preview plus spill metadata (file path and total byte count).
    public static func cap(
        _ text: String,
        label: String = "output",
        fileExtension: String = "txt",
        maxBytes: Int = defaultMaxBytes,
        previewBytes: Int = defaultPreviewBytes,
        spillDirectory: URL? = nil,
        writeFile: ((Data, URL) throws -> Void)? = nil
    ) -> ToolOutputCapResult {
        let totalBytes = text.utf8.count
        let effectiveMaxBytes = max(0, maxBytes)
        if totalBytes <= effectiveMaxBytes {
            return ToolOutputCapResult(
                text: text,
                spilled: false,
                totalBytes: totalBytes,
                spillPath: nil
            )
        }

        let effectivePreviewBytes = min(max(0, previewBytes), effectiveMaxBytes)
        let preview = utf8SafePrefix(text, maxBytes: effectivePreviewBytes)
        let directory = spillDirectory ?? defaultSpillDirectory()
        let safeLabel = sanitizeToken(label, fallback: "output")
        let safeExt = sanitizeExtension(fileExtension, fallback: "txt")
        let filename = "\(safeLabel)-\(UUID().uuidString.lowercased()).\(safeExt)"
        let fileURL = directory.appendingPathComponent(filename, isDirectory: false)
        let payload = Data(text.utf8)

        let writer = writeFile ?? writePrivateFile
        do {
            try writer(payload, fileURL)
            let footer = "[Output truncated: \(totalBytes) bytes exceeded \(effectiveMaxBytes)-byte cap. Full output saved to: \(fileURL.path)]"
            let bounded = preview.isEmpty ? footer : "\(preview)\n\n\(footer)"
            return ToolOutputCapResult(
                text: bounded,
                spilled: true,
                totalBytes: totalBytes,
                spillPath: fileURL.path
            )
        } catch {
            let footer = "[Output truncated: \(totalBytes) bytes exceeded \(effectiveMaxBytes)-byte cap. Could not spill full output to disk: \(error.localizedDescription)]"
            let bounded = preview.isEmpty ? footer : "\(preview)\n\n\(footer)"
            return ToolOutputCapResult(
                text: bounded,
                spilled: false,
                totalBytes: totalBytes,
                spillPath: nil
            )
        }
    }

    /// Extracts the MCP tool name when `request` is a JSON-RPC `tools/call` request.
    public static func extractToolName(from request: Data) -> String? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: request),
              let object = value.objectValue,
              object["method"]?.stringValue == "tools/call",
              let params = object["params"]?.objectValue,
              let name = params["name"]?.stringValue,
              !name.isEmpty
        else {
            return nil
        }
        return name
    }

    /// Caps oversized text blocks in a JSON-RPC `tools/call` response for snapshot and log tools.
    /// Responses for other tools, or responses within `maxBytes`, are returned unchanged.
    public static func capMcpResponse(
        _ response: Data,
        toolName: String?,
        maxBytes: Int = defaultMaxBytes,
        previewBytes: Int = defaultPreviewBytes,
        spillDirectory: URL? = nil,
        writeFile: ((Data, URL) throws -> Void)? = nil
    ) -> Data {
        // In a UTF-8 JSON object from the daemon, no decoded string can
        // contain more bytes than the entire response, even with escapes.
        if response.count <= maxBytes, response.starts(with: "{\"".utf8) { return response }
        guard let toolName,
              cappedMcpTools.contains(toolName),
              let value = try? JSONDecoder().decode(JSONValue.self, from: response),
              var object = value.objectValue,
              var result = object["result"]?.objectValue,
              var content = result["content"]?.arrayValue
        else {
            return response
        }

        let effectiveMaxBytes = max(0, maxBytes)
        var modified = false

        for idx in content.indices {
            guard var block = content[idx].objectValue,
                  block["type"]?.stringValue == "text",
                  let text = block["text"]?.stringValue,
                  text.utf8.count > effectiveMaxBytes
            else {
                continue
            }

            let capped = cap(
                text,
                label: toolName,
                fileExtension: "txt",
                maxBytes: effectiveMaxBytes,
                previewBytes: previewBytes,
                spillDirectory: spillDirectory,
                writeFile: writeFile
            )
            block["text"] = .string(capped.text)
            content[idx] = .object(block)
            modified = true
        }

        guard modified else {
            return response
        }

        result["content"] = .array(content)
        object["result"] = .object(result)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(JSONValue.object(object))) ?? response
    }

    private static func writePrivateFile(_ data: Data, to fileURL: URL) throws {
        try withSpillFile(at: fileURL) { try $0.write(contentsOf: data) }
    }

    static func withSpillFile(at url: URL, write: (FileHandle) throws -> Void) throws {
        let directory = try openSpillDirectory(url.deletingLastPathComponent())
        defer { close(directory) }
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.contains("/"), !name.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        let file = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw spillError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var created = stat()
        guard fstat(file, &created) == 0 else { throw spillError() }

        func stillOurs(in parent: Int32) -> Bool {
            var current = stat()
            return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
                && current.st_dev == created.st_dev && current.st_ino == created.st_ino
        }

        do {
            guard created.st_uid == geteuid(), created.st_nlink == 1,
                  created.st_mode & S_IFMT == S_IFREG, created.st_mode & 0o7777 == 0o600
            else { throw POSIXError(.EACCES) }
            try requirePrivateAccess(file)
            try write(handle)
            // Reopen the path without creating directories. A rename can leave a valid
            // descriptor while the name we would give the caller points elsewhere.
            let resolved = try openSpillDirectory(url.deletingLastPathComponent(), create: false)
            defer { close(resolved) }
            guard stillOurs(in: resolved) else { throw POSIXError(.EIO) }
            try handle.close()
        } catch {
            // Never follow a replacement link or remove a different file after a failed write.
            if stillOurs(in: directory) { unlinkat(directory, name, 0) }
            try? handle.close()
            throw error
        }
    }

    private static func requirePrivateAccess(_ descriptor: Int32) throws {
        #if canImport(Darwin)
        // Inherited macOS ACLs can grant access beyond the POSIX owner bits.
        if let permissions = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(permissions))
            throw POSIXError(.EACCES)
        }
        guard errno == ENOENT else { throw spillError() }
        #endif
    }

    private static func openSpillDirectory(_ url: URL, create: Bool = true) throws -> Int32 {
        var parts = url.pathComponents
        guard url.isFileURL, parts.count > 1, parts.first == "/" else { throw POSIXError(.EINVAL) }
        #if canImport(Darwin)
        // Darwin exposes its temporary roots through the system aliases /var and /tmp.
        if parts[1] == "var" || parts[1] == "tmp" { parts.insert("private", at: 1) }
        #endif
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var directory = open("/", flags)
        guard directory >= 0 else { throw spillError() }
        do {
            // Resolve each component against its open parent. Never change permissions on a directory we find.
            for name in parts.dropFirst() {
                guard name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else {
                    throw POSIXError(.EINVAL)
                }
                var child = openat(directory, name, flags)
                if create, child < 0, errno == ENOENT {
                    guard mkdirat(directory, name, 0o700) == 0 || errno == EEXIST else { throw spillError() }
                    child = openat(directory, name, flags)
                }
                guard child >= 0 else { throw spillError() }
                close(directory)
                directory = child
            }
            var info = stat()
            guard fstat(directory, &info) == 0, isPrivateSpillDirectory(info) else { throw POSIXError(.EACCES) }
            try requirePrivateAccess(directory)
            return directory
        } catch {
            close(directory)
            throw error
        }
    }

    static func isPrivateSpillDirectory(_ info: stat) -> Bool {
        info.st_uid == geteuid() && info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o7777 == 0o700
    }

    private static func spillError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func sanitizeToken(_ raw: String, fallback: String) -> String {
        let filtered = raw.unicodeScalars.filter { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || scalar == "-"
                || scalar == "_"
        }
        let result = String(String.UnicodeScalarView(filtered))
        return result.isEmpty ? fallback : result
    }

    private static func sanitizeExtension(_ raw: String, fallback: String) -> String {
        let filtered = raw.unicodeScalars.filter { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        }
        let result = String(String.UnicodeScalarView(filtered)).lowercased()
        return result.isEmpty ? fallback : result
    }
}
