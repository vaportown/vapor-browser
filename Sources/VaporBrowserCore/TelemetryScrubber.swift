import CryptoKit
import Foundation

// MARK: - Scrubbing free text before it leaves the machine

/// Removes personal data and secrets from text that has to be sent, such as a crash reason.
public enum TelemetryScrubber {
    public static let maxMessageBytes = 1024

    private static let rules: [(NSRegularExpression, String)] = {
        let patterns: [(String, String)] = [
            // URL userinfo: scheme://user:pass@host
            (#"([A-Za-z][A-Za-z0-9+.\-]*://)[^/\s@]+@"#, "$1[redacted]@"),
            // Home directories on macOS and Linux
            (#"/(?:Users|home)/[^/\s]+"#, "~"),
            (#"/private/var/folders/[^\s]+"#, "[tmp]"),
            // Emails
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "[email]"),
            // JWTs
            (#"eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+"#, "[jwt]"),
            // Bearer tokens
            (#"(?i)bearer\s+[A-Za-z0-9._~+/=\-]+"#, "Bearer [redacted]"),
            // API keys shaped like sk-..., sk_live_...
            (#"\bsk[-_][A-Za-z0-9_\-]{8,}"#, "[key]"),
            // AWS access keys and secret assignments
            (#"\b(AKIA|ASIA)[A-Z0-9]{16}\b"#, "[aws-key]"),
            (#"(?i)(aws_secret_access_key|aws_session_token)\s*[=:]\s*\S+"#, "$1=[redacted]"),
            // token=..., password=..., secret=..., api_key=...
            (#"(?i)\b(token|access_token|refresh_token|password|passwd|pwd|secret|api_key|apikey)\s*[=:]\s*[^\s&;,]+"#, "$1=[redacted]"),
        ]
        return patterns.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
        }
    }()

    public static func scrub(_ text: String) -> String {
        var result = text
        for (regex, template) in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return truncate(result, toBytes: maxMessageBytes)
    }

    static func truncate(_ text: String, toBytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var out = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            if used + size > limit { break }
            out.append(character)
            used += size
        }
        return out
    }

    /// A module name with any directory removed: `/Applications/X.app/Contents/MacOS/vapor-browser` -> `vapor-browser`.
    public static func moduleName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "?" }
        let last = raw.split(separator: "/").last.map(String.init) ?? raw
        return scrub(last)
    }

    /// `sha256(salt || value)` hex, for grouping keys that must not be revealed.
    public static func saltedHash(_ value: String, salt: String) -> String {
        SHA256.hash(data: Data((salt + value).utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Crash reports

/// A crash read from MetricKit, reduced to what may be sent. Built by the app from
/// `MXCrashDiagnostic` (or `DiagnosticReport` on macOS 27) on the launch after the crash.
public struct CrashReportInput: Equatable, Sendable {
    public struct Frame: Equatable, Sendable {
        public var module: String?
        public var offset: UInt64?

        public init(module: String?, offset: UInt64?) {
            self.module = module
            self.offset = offset
        }
    }

    public var appVersion: String?
    public var exceptionType: Int?
    public var exceptionCode: Int?
    public var signal: Int?
    public var terminationReason: String?
    public var objcExceptionName: String?
    public var objcExceptionMessage: String?
    /// The crashed thread's frames, innermost first.
    public var frames: [Frame]

    public init(appVersion: String?, exceptionType: Int? = nil, exceptionCode: Int? = nil, signal: Int? = nil,
                terminationReason: String? = nil, objcExceptionName: String? = nil,
                objcExceptionMessage: String? = nil, frames: [Frame]) {
        self.appVersion = appVersion
        self.exceptionType = exceptionType
        self.exceptionCode = exceptionCode
        self.signal = signal
        self.terminationReason = terminationReason
        self.objcExceptionName = objcExceptionName
        self.objcExceptionMessage = objcExceptionMessage
        self.frames = frames
    }

    static let signalNames: [Int: String] = [
        4: "SIGILL", 5: "SIGTRAP", 6: "SIGABRT", 7: "SIGEMT", 8: "SIGFPE", 9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV",
        12: "SIGSYS", 13: "SIGPIPE", 15: "SIGTERM",
    ]

    static let exceptionNames: [Int: String] = [
        1: "EXC_BAD_ACCESS", 2: "EXC_BAD_INSTRUCTION", 3: "EXC_ARITHMETIC", 4: "EXC_EMULATION",
        5: "EXC_SOFTWARE", 6: "EXC_BREAKPOINT", 10: "EXC_CRASH", 11: "EXC_RESOURCE", 12: "EXC_GUARD",
    ]

    /// The exception type shown in the report: an Objective-C exception name, else the Mach
    /// exception, else the signal.
    public var typeName: String {
        if let objcExceptionName, !objcExceptionName.isEmpty { return TelemetryScrubber.scrub(objcExceptionName) }
        if let exceptionType, let name = Self.exceptionNames[exceptionType] { return name }
        if let signal, let name = Self.signalNames[signal] { return name }
        return "Crash"
    }

    public var scrubbedMessage: String {
        var parts: [String] = []
        if let signal { parts.append(Self.signalNames[signal] ?? "signal \(signal)") }
        if let exceptionCode { parts.append("code \(exceptionCode)") }
        if let objcExceptionMessage, !objcExceptionMessage.isEmpty { parts.append(objcExceptionMessage) }
        if let terminationReason, !terminationReason.isEmpty { parts.append(terminationReason) }
        return TelemetryScrubber.scrub(parts.joined(separator: "; "))
    }
}

public enum CrashReportBuilder {
    public static let maxFrames = 64

    /// `$exception` properties: one entry in `$exception_list` with scrubbed type, value, and
    /// frames (module and offset only, no paths), plus a fingerprint from the type and top frames.
    public static func exceptionProperties(_ crash: CrashReportInput) -> [String: JSONValue] {
        let frames = crash.frames.prefix(maxFrames).map { frame -> (module: String, function: String) in
            let module = TelemetryScrubber.moduleName(frame.module)
            let function = frame.offset.map { "0x" + String($0, radix: 16) } ?? "?"
            return (module, function)
        }
        let fingerprintSource = ([crash.typeName] + frames.prefix(8).map { "\($0.module)+\($0.function)" })
            .joined(separator: "|")
        let fingerprint = SHA256.hash(data: Data(fingerprintSource.utf8)).map { String(format: "%02x", $0) }.joined()
        // PostHog expects outermost frame first.
        let posthogFrames: [JSONValue] = frames.reversed().map { frame in
            .object([
                "platform": .string("custom"),
                "lang": .string("swift"),
                "module": .string(frame.module),
                "function": .string(frame.function),
                "in_app": .bool(frame.module == "vapor-browser" || frame.module == "vapor-engram-worker"),
            ])
        }
        var properties: [String: JSONValue] = [
            "$exception_list": .array([
                .object([
                    "type": .string(crash.typeName),
                    "value": .string(crash.scrubbedMessage),
                    "mechanism": .object(["handled": .bool(false), "type": .string("metrickit")]),
                    "stacktrace": .object(["type": .string("raw"), "frames": .array(posthogFrames)]),
                ]),
            ]),
            "$exception_fingerprint": .string(fingerprint),
            "handled": .bool(false),
        ]
        if let version = crash.appVersion, TelemetryAllowlist.isVersion(version) {
            properties["crash_app_version"] = .string(version)
        }
        return properties
    }
}
