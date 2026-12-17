// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Compare like inputs only. Discard URLs, individual values, record counts,
/// and unbounded dictionaries before computing a private structural digest.
struct CapabilityProjection: Sendable, Codable, Equatable {
    let rung: CapabilityRung
    let shape: String
    let accepted: Bool

    init(rung: CapabilityRung, payload: JSONValue, accepted: Bool) {
        self.rung = rung
        self.accepted = accepted
        let input: JSONValue
        if rung == .networkTap || rung == .warmFetch {
            input = payload.arrayValue?.last?["body"] ?? .null
        } else {
            input = payload
        }
        var remaining = 160
        shape = LearnedWorkflow.digest(Self.structure(input, depth: 6, remaining: &remaining))
    }

    private static func structure(_ value: JSONValue, depth: Int, remaining: inout Int) -> String {
        guard depth > 0, remaining > 0 else { return "*" }
        remaining -= 1
        switch value {
        case .null: return "null"
        case .string: return "s"
        case .int, .double: return "n"
        case .bool: return "b"
        case .array(let items):
            guard let first = items.first else { return "[]" }
            return "[" + structure(first, depth: depth - 1, remaining: &remaining) + "]"
        case .object(let object):
            // Viewer IDs and user-controlled labels often serve as dictionary keys.
            guard object.count <= 48, object.keys.allSatisfy({ key in
                !key.isEmpty && key.utf8.count <= 64 && key.utf8.allSatisfy { byte in
                    byte == 95 || (65...90).contains(byte) || (97...122).contains(byte)
                }
            }) else { return "{*}" }
            var fields: [String] = []
            for key in object.keys.sorted() {
                guard remaining > 0, let child = object[key] else { fields.append("*"); break }
                fields.append(key + ":" + structure(child, depth: depth - 1, remaining: &remaining))
            }
            return "{" + fields.joined(separator: ",") + "}"
        }
    }
}

/// Feed in completion order. A new optional field on a successful response
/// becomes a valid example. An unfamiliar input matters only if projection failed.
struct ProjectionHistory {
    private var accepted: [String: Set<String>] = [:]
    private(set) var rejected: [String: Int] = [:]
    private(set) var changed: [String: Int] = [:]

    mutating func observe(_ check: CapabilityProjection) {
        let rung = check.rung.rawValue
        if check.accepted {
            accepted[rung, default: []].insert(check.shape)
        } else {
            rejected[rung, default: 0] += 1
            if let previous = accepted[rung], !previous.contains(check.shape) {
                changed[rung, default: 0] += 1
            }
        }
    }
}
