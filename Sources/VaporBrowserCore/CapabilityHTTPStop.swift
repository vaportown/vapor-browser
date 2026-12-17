// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// A refusal or outage ends the operation. Keep only the category and delay,
/// even when the server sends an HTML challenge or a JSON payload that would pass a fixture.
public struct CapabilityHTTPStop: Error, LocalizedError, Sendable, Equatable {
    private let status: Int
    public let reason: String
    public let retryAfterMs: UInt64?

    public init?(status: Int, retryAfterMs: UInt64? = nil) {
        switch status {
        case 429: reason = "rate_limited"
        case 401: reason = "signed_out"
        case 403: reason = "access_denied"
        case 408, 500...599: reason = "service_error"
        default: return nil
        }
        self.status = status
        self.retryAfterMs = retryAfterMs
    }

    public var errorDescription: String? {
        switch reason {
        case "signed_out": return "The site requires sign-in. Sign in to the selected profile before continuing."
        case "access_denied": return "The site refused access. Check permissions before continuing."
        default: return "The site returned \(reason). Check the wait time with vapor-browser op health --profile <name>."
        }
    }

    /// A group of requests can finish together. Preserve a throttle and the longest
    /// advertised delay even if they came from different responses.
    public static func strongest(_ exchanges: [NetworkTapExchange]) -> Self? {
        strongestStop(exchanges.compactMap { Self(status: $0.status, retryAfterMs: $0.retryAfterMs) })
    }

    public static func strongestStop(_ stops: [Self]) -> Self? {
        guard var selected = stops.first else { return nil }
        var retry: UInt64?
        for stop in stops {
            if stop.status == 429 || (selected.status != 429 && stop.status == 401) { selected = stop }
            if let delay = stop.retryAfterMs { retry = max(retry ?? 0, delay) }
        }
        return Self(status: selected.status, retryAfterMs: retry)
    }

    /// Decode just the error fields on the main thread. A successful timeline may
    /// contain megabytes of posts which only the projection needs to decode.
    private struct Envelope: Decodable {
        let error, errors, ok, status, code, message: JSONValue?
    }

    public static func response(_ item: NetworkTapExchange) -> Self? {
        if let stop = Self(status: item.status, retryAfterMs: item.retryAfterMs) { return stop }
        guard (200..<300).contains(item.status), item.responseBody.utf8.count <= NetworkTapExchange.maxBodyBytes,
              let fields = try? JSONDecoder().decode(Envelope.self, from: Data(item.responseBody.utf8)),
              let stop = applicationError(in: .object([
                "errors": fields.errors, "error": fields.error, "ok": fields.ok,
                "code": fields.code, "status": fields.status, "message": fields.message,
              ].compactMapValues { $0 })) else { return nil }
        return Self(status: stop.status, retryAfterMs: item.retryAfterMs)
    }

    // The isolated page world uses the same set of explicit provider codes
    // before it can release the next queued request.
    public static let providerCodes: [String: Int] = [
        "429": 429, "rate_limit_exceeded": 429, "rate_limited": 429, "too_many_requests": 429, "throttled": 429,
        "401": 401, "unauthenticated": 401, "login_required": 401,
        "403": 403, "forbidden": 403, "access_denied": 403,
        "503": 503, "service_unavailable": 503,
    ]

    /// Some JSON and GraphQL APIs use a successful HTTP status for an error.
    /// Inspect only explicit error envelopes. Never match free text in a feed or post.
    static func applicationError(in payload: JSONValue, retryAfterMs: UInt64? = nil) -> Self? {
        func code(_ value: JSONValue?) -> Self? {
            if let status = value?.intValue, let number = Int(exactly: status) {
                return Self(status: number, retryAfterMs: retryAfterMs)
            }
            guard let text = value?.stringValue, text.utf8.count <= 64,
                  let status = providerCodes[text.lowercased()] else { return nil }
            return Self(status: status, retryAfterMs: retryAfterMs)
        }
        func failure(_ item: JSONValue) -> Self? {
            code(item["extensions"]?["code"]) ?? code(item["code"]) ?? code(item["status"]) ?? code(item)
        }
        if let errors = payload["errors"]?.arrayValue {
            var first: Self?
            for item in errors.prefix(32) {
                if let stop = failure(item) {
                    if stop.reason == "rate_limited" { return stop }
                    first = first ?? stop
                }
            }
            if let first { return first }
        }
        if let error = payload["error"], let stop = failure(error) { return stop }
        if payload["ok"] == .bool(false) || payload["status"] == .string("fail") || payload["status"] == .string("error") {
            return failure(payload) ?? code(payload["message"])
        }
        return nil
    }

    /// RFC 9110 section 10.2.3 permits delay-seconds and HTTP-date.
    public static func delay(_ field: String?, at now: Date = Date()) -> UInt64? {
        guard let field, field.utf8.count <= 80 else { return nil }
        let text = field.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !text.isEmpty, text.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        if text.utf8.allSatisfy({ (48...57).contains($0) }) {
            guard let seconds = UInt64(text), seconds <= UInt64(Int64.max) / 1_000 else { return nil }
            return seconds * 1_000
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let target = formatter.date(from: text) {
                let ms = target.timeIntervalSince(now) * 1_000
                guard ms.isFinite, ms < Double(Int64.max) else { return nil }
                return UInt64(max(0, ms.rounded(.up)))
            }
        }
        return nil
    }
}
