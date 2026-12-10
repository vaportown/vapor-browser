// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

public struct WorkflowProblem: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Stable, structural target. The signature is a digest of control attributes, never entered text.
public struct WorkflowStep: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case click, fill }
    public let kind: Kind
    public let tag: String
    public let attribute: String
    public let key: String
    public let signature: String

    public func validate() throws {
        let tags = kind == .click ? ["button", "a", "input"] : ["input", "textarea"]
        guard tags.contains(tag), ["id", "data-testid"].contains(attribute),
              LearnedWorkflow.validKey(key), LearnedWorkflow.isDigest(signature) else {
            throw WorkflowProblem("The demonstration contains an unsupported control.")
        }
    }
}

public struct WorkflowAction: Codable, Equatable, Sendable {
    public let step: Int
    public let value: String?
}

public struct LearnedWorkflow: Codable, Equatable, Sendable {
    public let version: Int
    public let name: String
    public let profile: String
    public let origin: String
    public let documentDigest: String
    public let steps: [WorkflowStep]

    public init(name: String, profile: String, origin: String, documentDigest: String, steps: [WorkflowStep]) throws {
        version = 1
        self.name = name
        self.profile = profile
        self.origin = origin
        self.documentDigest = documentDigest
        self.steps = steps
        try validate()
    }

    public static func validKey(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 80 && text.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 95, 46, 58].contains($0)
        }
    }

    public static func validName(_ name: String) -> Bool {
        validKey(name) && name.first?.isLetter == true && !name.contains(":")
    }

    public static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func origin(of url: URL?) throws -> String {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil else {
            throw WorkflowProblem("Choose an open HTTP or HTTPS page.")
        }
        parts.scheme = scheme
        parts.host = host
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        guard let origin = parts.string else { throw WorkflowProblem("Invalid page origin.") }
        return origin
    }

    public func validate() throws {
        guard version == 1, Self.validName(name), (try? StoreId.normalizeProfile(profile)) == profile,
              (try? Self.origin(of: URL(string: origin))) == origin, Self.isDigest(documentDigest),
              (1...32).contains(steps.count) else {
            throw WorkflowProblem("Invalid workflow. Teach 1–32 actions in one document using a persistent profile.")
        }
        try steps.forEach { try $0.validate() }
    }

    /// Bind a DOM approval to the live profile and document and to the exact locally loaded program.
    /// Website account identity is verified by the person in the native handoff.
    public func writeScope(liveProfile: String, liveURL: URL, module: String) throws -> EngramWriteScope {
        let liveOrigin = try Self.origin(of: liveURL)
        let document = Self.digest(liveURL.absoluteString)
        guard liveOrigin == origin, liveProfile == profile, document == documentDigest else {
            throw WorkflowProblem("Open the original workflow page in its teaching profile.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let manifest = String(decoding: try encoder.encode(self), as: UTF8.self)
        return try EngramWriteScope(profile: liveProfile, origin: liveOrigin, subject: document, capability: name,
                                    revision: Self.digest(manifest + "\n" + module))
    }

    /// Parameter names use the one-based action index, making gaps and repeated fills unambiguous.
    public var parameters: [String] {
        steps.indices.filter { steps[$0].kind == .fill }.map { "input\($0 + 1)" }
    }

    public var module: String {
        let entries = steps.enumerated().map { index, step in
            step.kind == .click ? "    {step: \(index)}" : "    {step: \(index), value: input.input\(index + 1)}"
        }
        return "export function transform(input) {\n  return [\n" + entries.joined(separator: ",\n") + "\n  ];\n}\n"
    }

    /// The editable module can skip a demonstrated step or transform a supplied value.
    /// It cannot introduce a control or repeat a dispatched operation.
    public func actions(from output: JSONValue) throws -> [WorkflowAction] {
        guard let list = output.arrayValue, (1...steps.count).contains(list.count) else {
            throw WorkflowProblem("The module must return a nonempty list of demonstrated actions.")
        }
        var actions: [WorkflowAction] = []
        for item in list {
            guard let object = item.objectValue, case .int(let raw) = object["step"],
                  raw >= 0, raw < steps.count, Int(raw) > (actions.last?.step ?? -1) else {
                throw WorkflowProblem("The module returned an unknown, repeated or out-of-order step.")
            }
            let index = Int(raw)
            let value = object["value"]?.stringValue
            if steps[index].kind == .fill {
                guard object.count == 2, let value, Self.displayableValue(value) else {
                    throw WorkflowProblem("Each fill needs a plain, printable value of at most 160 characters.")
                }
            } else if object.count != 1 {
                throw WorkflowProblem("A click cannot take arguments.")
            }
            actions.append(WorkflowAction(step: index, value: value))
        }
        return actions
    }

    public static func displayableValue(_ value: String) -> Bool {
        value.utf8.count <= 160 && value.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && ![.format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }
    }
}

public struct WorkflowLibrary: Sendable {
    public let root: URL
    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/vapor-browser/library/workflows", isDirectory: true)) {
        self.root = root
    }

    private func scope(_ profile: String, _ origin: String) -> URL {
        root.appendingPathComponent(LearnedWorkflow.digest(profile + "\n" + origin), isDirectory: true)
    }

    public func directory(profile: String, origin: String, name: String) throws -> URL {
        guard LearnedWorkflow.validName(name) else { throw WorkflowProblem("Use a workflow name starting with a letter and containing letters, digits, dots, underscores or hyphens.") }
        return scope(profile, origin).appendingPathComponent(name, isDirectory: true)
    }

    public func install(_ workflow: LearnedWorkflow) throws -> URL {
        try workflow.validate()
        let fm = FileManager.default
        let destination = try directory(profile: workflow.profile, origin: workflow.origin, name: workflow.name)
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = parent.appendingPathComponent("." + UUID().uuidString)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { if fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) } }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for (name, data) in [("workflow.json", try encoder.encode(workflow)), ("transform.js", Data(workflow.module.utf8))] {
            let file = temporary.appendingPathComponent(name)
            guard fm.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw WorkflowProblem("Could not save the learned workflow.")
            }
        }
        try fm.moveItem(at: temporary, to: destination)
        return destination
    }

    public func load(profile: String, origin: String, name: String) throws -> (LearnedWorkflow, String) {
        let dir = try directory(profile: profile, origin: origin, name: name)
        let record = try metadata(dir, profile: profile, origin: origin, name: name)
        guard let module = String(data: try read(dir.appendingPathComponent("transform.js")), encoding: .utf8) else {
            throw WorkflowProblem("The workflow module must be UTF-8.")
        }
        return (record, module)
    }

    public func list(profile: String, origin: String) throws -> [LearnedWorkflow] {
        let dir = scope(profile, origin)
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        return try files.filter { LearnedWorkflow.validName($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try metadata($0, profile: profile, origin: origin, name: $0.lastPathComponent) }
    }

    private func metadata(_ dir: URL, profile: String, origin: String, name: String) throws -> LearnedWorkflow {
        let record = try JSONDecoder().decode(LearnedWorkflow.self, from: read(dir.appendingPathComponent("workflow.json")))
        try record.validate()
        guard record.profile == profile, record.origin == origin, record.name == name else {
            throw WorkflowProblem("Workflow scope changed.")
        }
        return record
    }

    private func read(_ file: URL) throws -> Data {
        guard try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true else {
            throw WorkflowProblem("Invalid workflow file.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 65_537) ?? Data()
        guard data.count <= 65_536 else { throw WorkflowProblem("Workflow file exceeds 64 KiB.") }
        return data
    }
}
