// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// Canonical MCP tools and CLI parsers for offscreen scrolling and 4-rung site capabilities.
public enum SiteCapabilityCommand: String, CaseIterable, Sendable {
    case scroll = "scroll"
    case opList = "op_list"
    case opRun = "op_run"
    case opPrepare = "op_prepare"
    case opTest = "op_test"

    public var toolName: String { "browser_" + rawValue }

    public var tool: McpToolDefinition {
        let nonEmptyString: JSONValue = .object(["type": .string("string"), "minLength": .int(1)])
        switch self {
        case .scroll:
            return McpToolDefinition(
                name: toolName,
                description: "Scroll an open tab or scrollable container while pumping animation frames for offscreen virtualized feeds, invalidating prior snapshot refs.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "tabId": nonEmptyString,
                        "direction": .object([
                            "type": .string("string"),
                            "enum": .array([.string("down"), .string("up")]),
                            "description": .string("Scroll direction ('down' or 'up', default 'down')."),
                        ]),
                        "pages": .object([
                            "type": .string("number"),
                            "description": .string("Viewport heights per scroll step (0.1 to 20.0, default 1.0)."),
                        ]),
                        "count": .object([
                            "type": .string("integer"),
                            "minimum": .int(1),
                            "maximum": .int(50),
                            "description": .string("Number of scroll steps to run (1 to 50, default 1)."),
                        ]),
                        "selector": .object([
                            "type": .string("string"),
                            "description": .string("Optional CSS selector of a scrollable container element."),
                        ]),
                        "countSelector": .object([
                            "type": .string("string"),
                            "description": .string("Optional CSS selector counted after scrolling (for example 'article[data-testid=\"tweet\"]')."),
                        ]),
                        "settleMs": .object([
                            "type": .string("integer"),
                            "minimum": .int(0),
                            "maximum": .int(5000),
                            "description": .string("Milliseconds to settle after each step (0 to 5000, default 250)."),
                        ]),
                    ]),
                    "required": .array([.string("tabId")]),
                    "additionalProperties": .bool(false),
                ])
            )

        case .opList:
            return McpToolDefinition(
                name: toolName,
                description: "List built-in and installed versioned site capabilities, optionally filtered by domain prefix.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "domain": .object([
                            "type": .string("string"),
                            "description": .string("Optional domain prefix filter such as 'x', 'ahrefs', or 'gsc'."),
                        ]),
                    ]),
                    "additionalProperties": .bool(false),
                ])
            )

        case .opRun:
            return McpToolDefinition(
                name: toolName,
                description: "Run a read site capability across the 4-rung ladder with durable SQLite receipt replay. Calling on a confirmed-write capability prepares a write plan without side effects.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "capability": nonEmptyString,
                        "profile": nonEmptyString,
                        "key": .object([
                            "type": .string("string"),
                            "description": .string("Optional 64-character lowercase hex receipt key for idempotent replay or recovery."),
                        ]),
                        "tabId": .object([
                            "type": .string("string"),
                            "description": .string("Optional open tab identifier in the requested profile."),
                        ]),
                        "expectedSubject": .object([
                            "type": .string("string"),
                            "description": .string("Optional expected viewer handle or subject identifier; mismatches fail closed."),
                        ]),
                        "params": .object([
                            "type": .string("object"),
                            "description": .string("Typed capability input parameters."),
                        ]),
                        "maxRung": .object([
                            "type": .string("string"),
                            "enum": .array(CapabilityRung.allCases.map { .string($0.rawValue) }),
                            "description": .string("Optional fallback ceiling rung."),
                        ]),
                        "recover": .object([
                            "type": .string("boolean"),
                            "description": .string("When true, look up an earlier receipt key without executing a new observation."),
                        ]),
                        "attachments": .object([
                            "type": .string("array"),
                            "maxItems": .int(Int64(CapabilityAttachment.maxCount)),
                            "description": .string("Optional media attachments ({filename, mimeType, dataBase64, sha256?}) for write_confirmed capabilities."),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "filename": nonEmptyString,
                                    "mimeType": nonEmptyString,
                                    "dataBase64": nonEmptyString,
                                    "sha256": .object(["type": .string("string")]),
                                ]),
                                "required": .array([.string("filename"), .string("mimeType"), .string("dataBase64")]),
                                "additionalProperties": .bool(false),
                            ]),
                        ]),
                    ]),
                    "required": .array([.string("capability"), .string("profile")]),
                    "additionalProperties": .bool(false),
                ])
            )

        case .opPrepare:
            return McpToolDefinition(
                name: toolName,
                description: "Prepare a two-phase confirmed write plan after checking live viewer subject parity and unsettled write fences.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "capability": nonEmptyString,
                        "profile": nonEmptyString,
                        "key": .object([
                            "type": .string("string"),
                            "description": .string("Optional 64-character lowercase hex receipt key."),
                        ]),
                        "tabId": .object([
                            "type": .string("string"),
                            "description": .string("Optional open tab identifier in the requested profile."),
                        ]),
                        "expectedSubject": .object([
                            "type": .string("string"),
                            "description": .string("Optional expected viewer handle or subject identifier."),
                        ]),
                        "params": .object([
                            "type": .string("object"),
                            "description": .string("Typed capability input parameters."),
                        ]),
                        "attachments": .object([
                            "type": .string("array"),
                            "maxItems": .int(Int64(CapabilityAttachment.maxCount)),
                            "description": .string("Optional media attachments ({filename, mimeType, dataBase64, sha256?}) for capabilities that support file uploads."),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "filename": nonEmptyString,
                                    "mimeType": nonEmptyString,
                                    "dataBase64": nonEmptyString,
                                    "sha256": .object(["type": .string("string")]),
                                ]),
                                "required": .array([.string("filename"), .string("mimeType"), .string("dataBase64")]),
                                "additionalProperties": .bool(false),
                            ]),
                        ]),
                    ]),
                    "required": .array([.string("capability"), .string("profile")]),
                    "additionalProperties": .bool(false),
                ])
            )

        case .opTest:
            return McpToolDefinition(
                name: toolName,
                description: "Grade a site capability's offline fixtures inside the isolated QuickJS sandbox without network access.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "capability": nonEmptyString,
                    ]),
                    "required": .array([.string("capability")]),
                    "additionalProperties": .bool(false),
                ])
            )
        }
    }

    public static func freshReceiptKey() -> String {
        let seed = "\(UUID().uuidString)-\(Date().timeIntervalSince1970)"
        return SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func isValidReceiptKey(_ text: String) -> Bool {
        LearnedWorkflow.isDigest(text)
    }

    public func command(_ args: [String: JSONValue]) throws -> DaemonCommand {
        let allowed = tool.inputSchema["properties"]?.objectValue ?? [:]
        guard args.keys.allSatisfy({ allowed[$0] != nil }) else {
            throw WorkflowArgumentError(detail: "Unrecognized argument for \(toolName).")
        }

        func requireNonEmpty(_ key: String) throws -> String {
            guard let raw = args[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                throw WorkflowArgumentError(detail: "Expected a non-empty string for '\(key)'.")
            }
            return raw
        }

        switch self {
        case .scroll:
            let tabId = try requireNonEmpty("tabId")
            let direction = args["direction"]?.stringValue ?? "down"
            let pages: Double
            if let rawPages = args["pages"] {
                guard let val = rawPages.doubleValue, val.isFinite else {
                    throw WorkflowArgumentError(detail: "'pages' must be a finite number.")
                }
                pages = val
            } else {
                pages = 1.0
            }
            let count: Int
            if let rawCount = args["count"] {
                guard let val = rawCount.intValue else {
                    throw WorkflowArgumentError(detail: "'count' must be an integer.")
                }
                count = Int(val)
            } else {
                count = 1
            }
            let settleMs: Int
            if let rawSettle = args["settleMs"] {
                guard let val = rawSettle.intValue else {
                    throw WorkflowArgumentError(detail: "'settleMs' must be an integer.")
                }
                settleMs = Int(val)
            } else {
                settleMs = 250
            }
            let req = try ScrollRequest(
                tabId: tabId,
                direction: direction,
                pages: pages,
                count: count,
                selector: args["selector"]?.stringValue,
                countSelector: args["countSelector"]?.stringValue,
                settleMs: settleMs
            ).validated()
            return .scroll(req)

        case .opList:
            let domain = args["domain"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .opList(domain: domain?.isEmpty == true ? nil : domain)

        case .opRun:
            let capId = try CapabilityId(validating: requireNonEmpty("capability"))
            let profile = try StoreId.normalizeProfile(requireNonEmpty("profile"))
            let recover = args["recover"]?.boolValue ?? false
            let key: String
            if let explicitKey = args["key"]?.stringValue, !explicitKey.isEmpty {
                guard LearnedWorkflow.isDigest(explicitKey) else {
                    throw WorkflowArgumentError(detail: "'key' must be a 64-character lowercase hex digest.")
                }
                key = explicitKey
            } else {
                guard !recover else {
                    throw WorkflowArgumentError(detail: "'key' is required when 'recover' is true.")
                }
                key = Self.freshReceiptKey()
            }
            let params: [String: JSONValue]
            if let rawParams = args["params"] {
                guard let obj = rawParams.objectValue else {
                    throw WorkflowArgumentError(detail: "'params' must be a JSON object.")
                }
                params = obj
            } else {
                params = [:]
            }
            let maxRung: CapabilityRung?
            if let rawMax = args["maxRung"]?.stringValue, !rawMax.isEmpty {
                guard let parsed = CapabilityRung(rawValue: rawMax) else {
                    throw WorkflowArgumentError(detail: "Invalid 'maxRung' value '\(rawMax)'.")
                }
                maxRung = parsed
            } else {
                maxRung = nil
            }
            let attachments = try Self.parseMCPAttachments(args["attachments"])
            return .opRun(
                CapabilityRunRequest(
                    key: key,
                    capability: capId,
                    profile: profile,
                    tabId: args["tabId"]?.stringValue,
                    expectedSubject: args["expectedSubject"]?.stringValue,
                    params: params,
                    maxRung: maxRung,
                    recover: recover,
                    attachments: attachments
                )
            )

        case .opPrepare:
            let capId = try CapabilityId(validating: requireNonEmpty("capability"))
            let profile = try StoreId.normalizeProfile(requireNonEmpty("profile"))
            let key: String
            if let explicitKey = args["key"]?.stringValue, !explicitKey.isEmpty {
                guard LearnedWorkflow.isDigest(explicitKey) else {
                    throw WorkflowArgumentError(detail: "'key' must be a 64-character lowercase hex digest.")
                }
                key = explicitKey
            } else {
                key = Self.freshReceiptKey()
            }
            let params: [String: JSONValue]
            if let rawParams = args["params"] {
                guard let obj = rawParams.objectValue else {
                    throw WorkflowArgumentError(detail: "'params' must be a JSON object.")
                }
                params = obj
            } else {
                params = [:]
            }
            let attachments = try Self.parseMCPAttachments(args["attachments"])
            return .opPrepare(
                CapabilityPrepareRequest(
                    key: key,
                    capability: capId,
                    profile: profile,
                    tabId: args["tabId"]?.stringValue,
                    expectedSubject: args["expectedSubject"]?.stringValue,
                    params: params,
                    attachments: attachments
                )
            )

        case .opTest:
            let capId = try CapabilityId(validating: requireNonEmpty("capability"))
            return .opTest(id: capId)
        }
    }

    /// Reads, validates, and encodes a local media file on the CLI side so the daemon never opens caller-supplied paths.
    public static func loadAttachment(at rawPath: String) throws -> CapabilityAttachment {
        let expanded = (rawPath as NSString).expandingTildeInPath
        let originalURL = URL(fileURLWithPath: expanded, isDirectory: false)
        let resolvedURL = originalURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDir) else {
            throw SiteCapabilityProblem("Attachment file not found at '\(rawPath)'.")
        }
        guard !isDir.boolValue else {
            throw SiteCapabilityProblem("Attachment path '\(rawPath)' is a directory, expected a media file.")
        }
        let values = try resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw SiteCapabilityProblem("Attachment path '\(rawPath)' must be a regular file.")
        }
        if let fileSize = values.fileSize {
            guard fileSize > 0, fileSize <= CapabilityAttachment.maxTotalRawBytes else {
                throw SiteCapabilityProblem(
                    "Attachment '\(originalURL.lastPathComponent)' size (\(fileSize) bytes) must be between 1 byte and \(CapabilityAttachment.maxTotalRawBytes / (1024 * 1024)) MiB."
                )
            }
        }
        let mimeType: String
        switch originalURL.pathExtension.lowercased() {
        case "jpg", "jpeg": mimeType = "image/jpeg"
        case "png": mimeType = "image/png"
        case "webp": mimeType = "image/webp"
        case "gif": mimeType = "image/gif"
        case "mp4", "m4v": mimeType = "video/mp4"
        case "mov": mimeType = "video/quicktime"
        default:
            throw SiteCapabilityProblem(
                "Unsupported attachment extension '.\(originalURL.pathExtension)' on '\(originalURL.lastPathComponent)'. Supported: jpg, jpeg, png, webp, gif, mp4, mov."
            )
        }
        let data: Data
        do {
            data = try Data(contentsOf: resolvedURL)
        } catch {
            throw SiteCapabilityProblem("Cannot read attachment '\(rawPath)': \(error.localizedDescription)")
        }
        guard !data.isEmpty, data.count <= CapabilityAttachment.maxTotalRawBytes else {
            throw SiteCapabilityProblem(
                "Attachment '\(originalURL.lastPathComponent)' exceeds the \(CapabilityAttachment.maxTotalRawBytes / (1024 * 1024)) MiB limit."
            )
        }
        let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return try CapabilityAttachment(
            filename: originalURL.lastPathComponent,
            mimeType: mimeType,
            byteLength: data.count,
            sha256: sha256,
            dataBase64: data.base64EncodedString()
        ).validated()
    }

    private static func parseMCPAttachments(_ raw: JSONValue?) throws -> [CapabilityAttachment] {
        guard let raw, raw != .null else { return [] }
        guard let array = raw.arrayValue else {
            throw WorkflowArgumentError(detail: "'attachments' must be an array of attachment objects.")
        }
        guard array.count <= CapabilityAttachment.maxCount else {
            throw WorkflowArgumentError(detail: "At most \(CapabilityAttachment.maxCount) attachments are allowed.")
        }
        let allowedKeys: Set<String> = ["filename", "mimeType", "dataBase64", "sha256"]
        var parsed: [CapabilityAttachment] = []
        parsed.reserveCapacity(array.count)
        for item in array {
            guard let obj = item.objectValue else {
                throw WorkflowArgumentError(detail: "Each attachment must be a JSON object.")
            }
            guard obj.keys.allSatisfy({ allowedKeys.contains($0) }) else {
                throw WorkflowArgumentError(detail: "Unrecognized field on attachment object.")
            }
            guard let filename = obj["filename"]?.stringValue,
                  let mimeType = obj["mimeType"]?.stringValue,
                  let dataBase64 = obj["dataBase64"]?.stringValue
            else {
                throw WorkflowArgumentError(detail: "Each attachment requires string fields 'filename', 'mimeType', and 'dataBase64'.")
            }
            guard let decoded = Data(base64Encoded: dataBase64, options: [.ignoreUnknownCharacters]),
                  !decoded.isEmpty
            else {
                throw WorkflowArgumentError(detail: "Attachment '\(filename)' contains invalid base64 data.")
            }
            let computedSha = SHA256.hash(data: decoded).map { String(format: "%02x", $0) }.joined()
            let shaToUse: String
            if let rawSha = obj["sha256"], rawSha != .null {
                guard let shaStr = rawSha.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                      !shaStr.isEmpty
                else {
                    throw WorkflowArgumentError(detail: "Attachment 'sha256' must be a non-empty hex string when provided.")
                }
                shaToUse = shaStr
            } else {
                shaToUse = computedSha
            }
            let attachment = CapabilityAttachment(
                filename: filename,
                mimeType: mimeType,
                byteLength: decoded.count,
                sha256: shaToUse,
                dataBase64: decoded.base64EncodedString()
            )
            parsed.append(try attachment.validated())
        }
        return try CapabilityAttachment.validateBatch(parsed)
    }

    /// Loads a user capability package directory (`manifest.json`, `project.js`, `fixtures.json`) on the CLI side
    /// so the daemon never reads caller-supplied filesystem paths.
    public static func loadPackageDirectory(at path: String) throws -> CapabilityPackage {
        let expanded = (path as NSString).expandingTildeInPath
        let dirURL = URL(fileURLWithPath: expanded, isDirectory: true)
        let manifestURL = dirURL.appendingPathComponent("manifest.json", isDirectory: false)
        let moduleURL = dirURL.appendingPathComponent("project.js", isDirectory: false)
        let fixturesURL = dirURL.appendingPathComponent("fixtures.json", isDirectory: false)

        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            throw SiteCapabilityProblem("Cannot read '\(manifestURL.path)': \(error.localizedDescription)")
        }
        let manifest: CapabilityManifest
        do {
            manifest = try JSONDecoder().decode(CapabilityManifest.self, from: manifestData)
        } catch {
            throw SiteCapabilityProblem("Invalid manifest.json: \(error.localizedDescription)")
        }

        let moduleSource: String
        do {
            moduleSource = try String(contentsOf: moduleURL, encoding: .utf8)
        } catch {
            throw SiteCapabilityProblem("Cannot read '\(moduleURL.path)': \(error.localizedDescription)")
        }

        var fixtures: [CapabilityFixture] = []
        if FileManager.default.fileExists(atPath: fixturesURL.path) {
            do {
                let fixData = try Data(contentsOf: fixturesURL)
                fixtures = try JSONDecoder().decode([CapabilityFixture].self, from: fixData)
            } catch {
                throw SiteCapabilityProblem("Invalid fixtures.json: \(error.localizedDescription)")
            }
        } else {
            let subDir = dirURL.appendingPathComponent("fixtures", isDirectory: true)
            if let files = try? FileManager.default.contentsOfDirectory(at: subDir, includingPropertiesForKeys: nil) {
                for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let data = try Data(contentsOf: file)
                    if let single = try? JSONDecoder().decode(CapabilityFixture.self, from: data) {
                        fixtures.append(single)
                    } else {
                        let list = try JSONDecoder().decode([CapabilityFixture].self, from: data)
                        fixtures.append(contentsOf: list)
                    }
                }
            }
        }

        return try CapabilityPackage(
            manifest: manifest,
            moduleSource: moduleSource,
            fixtures: fixtures,
            source: .userInstalled
        )
    }
}
