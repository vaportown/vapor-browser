// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// `CapabilityManifest.ignoredRefusalPaths`: a page service that refuses every request in this browser.
/// Only a plain 401 or 403 from a listed same-origin path, outside the read's own endpoints, is ignored.
public enum CapabilityRefusalPaths {
    /// Whether a response is a refusal from a listed path that must not stop the read.
    /// A 2xx error envelope is never ignored: only a 401 or 403 qualifies.
    public static func ignores(
        status: Int,
        retryAfterMs: UInt64?,
        url: String,
        operationOrigin: String,
        matchesOperation: Bool,
        prefixes: [String]
    ) -> Bool {
        guard !prefixes.isEmpty, status == 401 || status == 403, retryAfterMs == nil, !matchesOperation,
              let parsed = URL(string: url), (try? LearnedWorkflow.origin(of: parsed)) == operationOrigin
        else { return false }
        let path = parsed.path.isEmpty ? "/" : parsed.path
        // Each prefix ends with "/", so a match always stops at a path segment boundary.
        return prefixes.contains { path.hasPrefix($0) }
    }

    /// Why a prefix is unusable, or nil. A prefix names at least two whole path segments, ends with "/",
    /// and cannot cover the read's entry paths or overlap its tapped endpoints.
    static func problem(_ prefix: String, tapUrlSubstrings: [String], entryPathTemplates: [String]) -> String? {
        guard prefix.utf8.count <= 128, prefix.hasPrefix("/"), prefix.hasSuffix("/"),
              prefix.range(of: #"^/[A-Za-z0-9._~/-]+\z"#, options: .regularExpression) != nil
        else { return "must be a path of up to 128 bytes that starts and ends with '/'" }
        let segments = prefix.split(separator: "/", omittingEmptySubsequences: false).dropFirst().dropLast()
        guard segments.count >= 2, segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return "must name at least two whole path segments"
        }
        for tap in tapUrlSubstrings where tap.contains(prefix) || prefix.contains(tap)
            || tap.contains(prefix.dropLast()) {
            return "overlaps the tapped endpoint '\(tap)'"
        }
        for template in entryPathTemplates {
            // Compare the literal part of the entry path, before any placeholder or query.
            let literal = template.prefix { $0 != "{" && $0 != "?" }
            if (literal + "/").hasPrefix(prefix) || (literal.count > 1 && prefix.hasPrefix(literal)) {
                return "covers the entry path '\(template)'"
            }
        }
        return nil
    }
}
