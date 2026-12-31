// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// Shared origin-boundary policy for passive `NetworkTap`, `allowedApiOrigins`, and Rung 1b `warmFetch`.
public enum SiteCapabilityOriginPolicy {
    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]

    /// Returns true when `host` is an IPv4 or IPv6 literal rather than a DNS hostname.
    public static func isIPLiteralHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if lower.contains(":") || lower.hasPrefix("[") { return true }
        let labels = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, !last.isEmpty else { return true }
        return last.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// Returns true iff `candidateURL` is same-origin, same-site (`eTLD+1` via `PublicSuffixList`),
    /// or a sibling loopback endpoint relative to `baseURL`, without downgrading HTTPS to HTTP.
    public static func isSameSiteOrLoopback(baseURL: URL, candidateURL: URL) -> Bool {
        guard let baseScheme = baseURL.scheme?.lowercased(),
              let candScheme = candidateURL.scheme?.lowercased(),
              (baseScheme == "http" || baseScheme == "https"),
              (candScheme == "http" || candScheme == "https"),
              let baseHost = baseURL.host?.lowercased(),
              let candHost = candidateURL.host?.lowercased(),
              !baseHost.isEmpty, !candHost.isEmpty
        else {
            return false
        }
        if baseScheme == "https" && candScheme != "https" {
            return false
        }
        if let baseOrigin = try? LearnedWorkflow.origin(of: baseURL),
           let candOrigin = try? LearnedWorkflow.origin(of: candidateURL),
           baseOrigin == candOrigin
        {
            return true
        }
        let baseIsLoopback = loopbackHosts.contains(baseHost)
        let candIsLoopback = loopbackHosts.contains(candHost)
        if baseIsLoopback || candIsLoopback {
            return baseIsLoopback && candIsLoopback
        }
        if isIPLiteralHost(baseHost) || isIPLiteralHost(candHost) {
            return false
        }
        guard let baseSite = PublicSuffixList.registrableDomain(of: baseHost),
              let candSite = PublicSuffixList.registrableDomain(of: candHost)
        else {
            return false
        }
        return baseSite == candSite
    }

    public static func isSameSiteOrLoopback(baseOrigin: String, candidateOrigin: String) -> Bool {
        guard let baseURL = URL(string: baseOrigin),
              let candURL = URL(string: candidateOrigin)
        else {
            return false
        }
        return isSameSiteOrLoopback(baseURL: baseURL, candidateURL: candURL)
    }
}

/// A lower rung could send another request while the first one is unresolved.
package struct PendingSiteRequest: LocalizedError, Sendable {
    package init() {}
    package var errorDescription: String? {
        "A site request was pending. Browser stopped before scrolling."
    }
}

/// Actionable user-facing failure raised by site capability validation, grading, or execution.
public struct SiteCapabilityProblem: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    let outcome: CapabilityOutcome

    public init(_ message: String) {
        self.init(message, outcome: .failed)
    }

    init(_ message: String, outcome: CapabilityOutcome) {
        self.message = message
        self.outcome = outcome
    }

    public var errorDescription: String? { message }
}

/// Versioned site capability identifier (`<domain>.<resource>.<verb>@<major>`, e.g. `x.timeline.read@1`).
/// Validated strictly as an ASCII identifier with zero path separators or traversal segments.
public struct CapabilityId: Codable, Hashable, Comparable, CustomStringConvertible, Sendable {
    public let rawValue: String

    public init(validating raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (5...96).contains(trimmed.utf8.count),
              let atIndex = trimmed.firstIndex(of: "@"),
              trimmed[trimmed.index(after: atIndex)...].firstIndex(of: "@") == nil
        else {
            throw SiteCapabilityProblem("Capability identifier '\(raw)' must match <domain>.<resource>.<verb>@<major>.")
        }
        let namePart = String(trimmed[..<atIndex])
        let versionPart = String(trimmed[trimmed.index(after: atIndex)...])
        guard let version = Int(versionPart), (1...999).contains(version), String(version) == versionPart else {
            throw SiteCapabilityProblem("Capability version in '\(raw)' must be an integer between 1 and 999.")
        }
        let segments = namePart.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 3, segments.allSatisfy({ Self.isValidSegment($0) }) else {
            throw SiteCapabilityProblem("Capability name '\(namePart)' needs at least three lowercase segments separated by dots.")
        }
        self.rawValue = trimmed
    }

    private static func isValidSegment(_ segment: Substring) -> Bool {
        guard (1...32).contains(segment.utf8.count),
              let first = segment.utf8.first,
              (97...122).contains(first) || (48...57).contains(first)
        else {
            return false
        }
        return segment.utf8.allSatisfy { byte in
            (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
        }
    }

    public var description: String { rawValue }

    public var baseName: String {
        guard let at = rawValue.firstIndex(of: "@") else { return rawValue }
        return String(rawValue[..<at])
    }

    public var domain: String {
        String(baseName.split(separator: ".").first ?? "")
    }

    public var majorVersion: Int {
        guard let at = rawValue.firstIndex(of: "@") else { return 1 }
        return Int(rawValue[rawValue.index(after: at)...]) ?? 1
    }

    public static func < (lhs: CapabilityId, rhs: CapabilityId) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        try self.init(validating: container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Side-effect classification governing rung fallback and human confirmation fences.
public enum CapabilitySafety: String, Codable, Equatable, Sendable {
    case read
    case writeConfirmed = "write_confirmed"
}

/// Ordered execution rung from structured page tools down to interactive human handoff.
public enum CapabilityRung: String, Codable, Equatable, Comparable, CaseIterable, Sendable {
    case webMCP = "webmcp"
    case networkTap = "network_tap"
    case warmFetch = "warm_fetch"
    case uiMacro = "ui_macro"
    case handoff = "handoff"

    public var rank: Int {
        switch self {
        case .webMCP: return 0
        case .networkTap: return 1
        case .warmFetch: return 2
        case .uiMacro: return 3
        case .handoff: return 4
        }
    }

    public static func < (lhs: CapabilityRung, rhs: CapabilityRung) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Where a capability package came from.
public enum CapabilitySource: String, Codable, Equatable, Sendable {
    case builtIn = "built_in"
    case userInstalled = "user_installed"
}

/// Typed parameter declaration for a site capability.
public enum CapabilityParamType: String, Codable, Equatable, Sendable {
    case string
    case integer
    case number
    case boolean
    case array
}

public struct CapabilityParamSpec: Codable, Equatable, Sendable {
    public let name: String
    public let type: CapabilityParamType
    public let required: Bool
    public let summary: String
    public let defaultValue: JSONValue?
    /// Optional closed set of canonical string values allowed for `.string` or `.array` parameters.
    public let allowedValues: [String]?

    public init(
        name: String,
        type: CapabilityParamType,
        required: Bool = false,
        summary: String,
        defaultValue: JSONValue? = nil,
        allowedValues: [String]? = nil
    ) {
        self.name = name
        self.type = type
        self.required = required
        self.summary = summary
        self.defaultValue = defaultValue
        self.allowedValues = allowedValues
    }

    private enum CodingKeys: String, CodingKey {
        case name, type, required, summary, defaultValue, allowedValues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.type = try c.decode(CapabilityParamType.self, forKey: .type)
        self.required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.defaultValue = try c.decodeIfPresent(JSONValue.self, forKey: .defaultValue)
        self.allowedValues = try c.decodeIfPresent([String].self, forKey: .allowedValues)
    }
}

/// Read-only in-page probe verifying which signed-in subject owns the open session (`ViewerSubjectParity`).
public struct SubjectProbeSpec: Codable, Equatable, Sendable {
    /// Non-HttpOnly cookie name whose presence or hashed value identifies the signed-in subject (for example `twid`).
    public let cookieName: String?
    /// CSS selector locating the visible signed-in handle or identifier element.
    public let handleSelector: String?
    /// Optional attribute on `handleSelector` (for example `href`); when nil, reads trimmed `textContent`.
    public let handleAttribute: String?
    /// A single element carrying the signed-in account ID, independent of the display handle.
    public let viewerIdSelector: String?
    /// The account ID comes from this attribute on the matched element.
    public let viewerIdAttribute: String?
    /// A same-origin `localStorage` key holding the signed-in account ID, for apps that render no ID in the page.
    public let viewerIdStorageKey: String?
    /// A regular expression with one capture group that finds the account ID in the stored value.
    public let viewerIdStoragePattern: String?
    /// CSS selector whose presence indicates a signed-out page or login wall.
    public let signedOutSelector: String?
    /// Optional SSO or authentication origins (for example `https://accounts.google.com`) that confirm signed-out state when redirected to.
    public let signedOutOrigins: [String]

    public init(
        cookieName: String? = nil,
        handleSelector: String? = nil,
        handleAttribute: String? = nil,
        viewerIdSelector: String? = nil,
        viewerIdAttribute: String? = nil,
        viewerIdStorageKey: String? = nil,
        viewerIdStoragePattern: String? = nil,
        signedOutSelector: String? = nil,
        signedOutOrigins: [String] = []
    ) {
        self.cookieName = cookieName
        self.handleSelector = handleSelector
        self.handleAttribute = handleAttribute
        self.viewerIdSelector = viewerIdSelector
        self.viewerIdAttribute = viewerIdAttribute
        self.viewerIdStorageKey = viewerIdStorageKey
        self.viewerIdStoragePattern = viewerIdStoragePattern
        self.signedOutSelector = signedOutSelector
        self.signedOutOrigins = signedOutOrigins
    }

    private enum CodingKeys: String, CodingKey {
        case cookieName, handleSelector, handleAttribute, viewerIdSelector, viewerIdAttribute
        case viewerIdStorageKey, viewerIdStoragePattern
        case signedOutSelector, signedOutOrigins
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cookieName = try c.decodeIfPresent(String.self, forKey: .cookieName)
        self.handleSelector = try c.decodeIfPresent(String.self, forKey: .handleSelector)
        self.handleAttribute = try c.decodeIfPresent(String.self, forKey: .handleAttribute)
        self.viewerIdSelector = try c.decodeIfPresent(String.self, forKey: .viewerIdSelector)
        self.viewerIdAttribute = try c.decodeIfPresent(String.self, forKey: .viewerIdAttribute)
        self.viewerIdStorageKey = try c.decodeIfPresent(String.self, forKey: .viewerIdStorageKey)
        self.viewerIdStoragePattern = try c.decodeIfPresent(String.self, forKey: .viewerIdStoragePattern)
        self.signedOutSelector = try c.decodeIfPresent(String.self, forKey: .signedOutSelector)
        self.signedOutOrigins = try c.decodeIfPresent([String].self, forKey: .signedOutOrigins) ?? []
    }
}

/// Mirrors a same-origin readable cookie into a request header inside the page's own `fetch()` call
/// (for example `ct0` -> `x-csrf-token` or `JSESSIONID` -> `csrf-token`) without copying cookie values out of WebKit.
public struct Rung1CookieMirror: Codable, Hashable, Sendable {
    public let cookieName: String
    public let headerName: String
    /// Strips one matching pair of surrounding RFC 6265 double quotes (`"..."`) before writing the header.
    public let stripQuotes: Bool

    public init(cookieName: String, headerName: String, stripQuotes: Bool = false) {
        self.cookieName = cookieName
        self.headerName = headerName
        self.stripQuotes = stripQuotes
    }

    private enum CodingKeys: String, CodingKey {
        case cookieName, headerName, stripQuotes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cookieName = try c.decode(String.self, forKey: .cookieName)
        self.headerName = try c.decode(String.self, forKey: .headerName)
        self.stripQuotes = try c.decodeIfPresent(Bool.self, forKey: .stripQuotes) ?? false
    }
}

/// Rung 1a (`networkTap`) and Rung 1b (`warmFetch`) transport configuration.
public struct Rung1Spec: Codable, Equatable, Sendable {
    /// Substrings matching passive JSON responses in `NetworkTap`.
    public let tapUrlSubstrings: [String]
    /// Optional additional API origins (for example `https://api.x.com` or `https://api.stripe.com`) permitted for Rung 1a tap reads and Rung 1b in-tab fetches.
    public let allowedApiOrigins: [String]
    /// Optional GraphQL operation name for webpack bundle `queryId` discovery.
    public let graphqlOperationName: String?
    /// Optional fallback GraphQL `queryId` when bundle inspection does not report one.
    public let fallbackQueryId: String?
    /// Optional `window` global names scanned for webpack GraphQL chunks (defaults to scanning `window.webpackChunk*`).
    public let graphqlBundleGlobals: [String]
    /// Whether the QuickJS module supports `mode: "build_fetch"` for active in-tab `fetch()` (Rung 1b).
    public let warmFetchEnabled: Bool
    /// Optional scroll steps to run before reading `NetworkTap` when collecting paginated JSON exchanges.
    public let tapScrollPages: Int
    /// Optional parameter name overriding `tapScrollPages` dynamically (for example `scrollPages`).
    public let tapScrollPagesParam: String?
    /// Maximum milliseconds to wait for an initial matching `NetworkTap` exchange before scrolling or degrading (`0...15000`).
    public let tapWaitMs: Int
    /// Optional bounded UI steps executed before reading `NetworkTap` (for example switching timeline tabs).
    public let tapPreSteps: [CapabilityUIStep]
    /// Same-origin CSRF cookie-to-header mirrors applied inside the page during `warmFetch`.
    public let cookieMirrors: [Rung1CookieMirror]
    /// Optional response-body substrings. When set, the tap keeps only matching exchanges whose body contains one,
    /// and keeps them across `tapPreSteps` so a long list of other responses cannot push them out.
    public let tapBodySubstrings: [String]
    /// Skip the tap when the subject probe finds a signed-in viewer, because the site then answers from a host
    /// the tap does not read.
    public let tapSignedOutOnly: Bool

    public init(
        tapUrlSubstrings: [String] = [],
        allowedApiOrigins: [String] = [],
        graphqlOperationName: String? = nil,
        fallbackQueryId: String? = nil,
        graphqlBundleGlobals: [String] = [],
        warmFetchEnabled: Bool = false,
        tapScrollPages: Int = 0,
        tapScrollPagesParam: String? = nil,
        tapWaitMs: Int = 0,
        tapPreSteps: [CapabilityUIStep] = [],
        cookieMirrors: [Rung1CookieMirror] = [],
        tapBodySubstrings: [String] = [],
        tapSignedOutOnly: Bool = false
    ) {
        self.tapUrlSubstrings = tapUrlSubstrings
        self.allowedApiOrigins = allowedApiOrigins
        self.graphqlOperationName = graphqlOperationName
        self.fallbackQueryId = fallbackQueryId
        self.graphqlBundleGlobals = graphqlBundleGlobals
        self.warmFetchEnabled = warmFetchEnabled
        self.tapScrollPages = tapScrollPages
        self.tapScrollPagesParam = tapScrollPagesParam
        self.tapWaitMs = tapWaitMs
        self.tapPreSteps = tapPreSteps
        self.cookieMirrors = cookieMirrors
        self.tapBodySubstrings = tapBodySubstrings
        self.tapSignedOutOnly = tapSignedOutOnly
    }

    private enum CodingKeys: String, CodingKey {
        case tapUrlSubstrings, allowedApiOrigins, graphqlOperationName, fallbackQueryId, graphqlBundleGlobals
        case warmFetchEnabled, tapScrollPages, tapScrollPagesParam, tapWaitMs, tapPreSteps, cookieMirrors
        case tapBodySubstrings, tapSignedOutOnly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tapUrlSubstrings = try c.decodeIfPresent([String].self, forKey: .tapUrlSubstrings) ?? []
        self.allowedApiOrigins = try c.decodeIfPresent([String].self, forKey: .allowedApiOrigins) ?? []
        self.graphqlOperationName = try c.decodeIfPresent(String.self, forKey: .graphqlOperationName)
        self.fallbackQueryId = try c.decodeIfPresent(String.self, forKey: .fallbackQueryId)
        self.graphqlBundleGlobals = try c.decodeIfPresent([String].self, forKey: .graphqlBundleGlobals) ?? []
        self.warmFetchEnabled = try c.decodeIfPresent(Bool.self, forKey: .warmFetchEnabled) ?? false
        self.tapScrollPages = try c.decodeIfPresent(Int.self, forKey: .tapScrollPages) ?? 0
        self.tapScrollPagesParam = try c.decodeIfPresent(String.self, forKey: .tapScrollPagesParam)
        self.tapWaitMs = try c.decodeIfPresent(Int.self, forKey: .tapWaitMs) ?? 0
        self.tapPreSteps = try c.decodeIfPresent([CapabilityUIStep].self, forKey: .tapPreSteps) ?? []
        self.cookieMirrors = try c.decodeIfPresent([Rung1CookieMirror].self, forKey: .cookieMirrors) ?? []
        self.tapBodySubstrings = try c.decodeIfPresent([String].self, forKey: .tapBodySubstrings) ?? []
        self.tapSignedOutOnly = try c.decodeIfPresent(Bool.self, forKey: .tapSignedOutOnly) ?? false
    }

    // Leave out unset newer keys so packages that do not use them keep their revision digests.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tapUrlSubstrings, forKey: .tapUrlSubstrings)
        try c.encode(allowedApiOrigins, forKey: .allowedApiOrigins)
        try c.encodeIfPresent(graphqlOperationName, forKey: .graphqlOperationName)
        try c.encodeIfPresent(fallbackQueryId, forKey: .fallbackQueryId)
        try c.encode(graphqlBundleGlobals, forKey: .graphqlBundleGlobals)
        try c.encode(warmFetchEnabled, forKey: .warmFetchEnabled)
        try c.encode(tapScrollPages, forKey: .tapScrollPages)
        try c.encodeIfPresent(tapScrollPagesParam, forKey: .tapScrollPagesParam)
        try c.encode(tapWaitMs, forKey: .tapWaitMs)
        try c.encode(tapPreSteps, forKey: .tapPreSteps)
        try c.encode(cookieMirrors, forKey: .cookieMirrors)
        if !tapBodySubstrings.isEmpty { try c.encode(tapBodySubstrings, forKey: .tapBodySubstrings) }
        if tapSignedOutOnly { try c.encode(tapSignedOutOnly, forKey: .tapSignedOutOnly) }
    }
}

/// Multi-strategy semantic element locator for Rung 2 UI macros.
public struct SemanticLocator: Codable, Equatable, Sendable {
    public let testId: String?
    public let elementId: String?
    public let role: String?
    public let name: String?
    public let ariaLabel: String?
    public let placeholder: String?
    public let cssSelector: String?
    /// Optional container CSS selector limiting lookup to visible matching scope roots (topmost first).
    public let scopeSelector: String?
    /// Optional ordinal selector among visible matches (`"0"`..`"99"`, `"last"`, or `"{{index}}"`/`"{{index1}}"` inside a `repeat_group`).
    public let matchIndex: String?

    public init(
        testId: String? = nil,
        elementId: String? = nil,
        role: String? = nil,
        name: String? = nil,
        ariaLabel: String? = nil,
        placeholder: String? = nil,
        cssSelector: String? = nil,
        scopeSelector: String? = nil,
        matchIndex: String? = nil
    ) {
        self.testId = testId
        self.elementId = elementId
        self.role = role
        self.name = name
        self.ariaLabel = ariaLabel
        self.placeholder = placeholder
        self.cssSelector = cssSelector
        self.scopeSelector = scopeSelector
        self.matchIndex = matchIndex
    }

    public var isNonEmpty: Bool {
        [testId, elementId, role, name, ariaLabel, placeholder, cssSelector].contains {
            guard let value = $0 else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public static func isValidMatchIndex(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == raw, !raw.isEmpty else { return false }
        if raw == "last" || raw == "{{index}}" || raw == "{{index1}}" {
            return true
        }
        return isCanonicalMatchOrdinal(raw)
    }

    public static func isCanonicalMatchOrdinal(_ raw: String) -> Bool {
        if raw == "0" { return true }
        let bytes = Array(raw.utf8)
        guard (1...2).contains(bytes.count), (49...57).contains(bytes[0]) else {
            return false
        }
        return bytes.dropFirst().allSatisfy { (48...57).contains($0) }
    }
}

/// Bounded Rung 2 UI interaction step.
public struct CapabilityUIStep: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case navigate
        case waitFor = "wait_for"
        case scroll
        case click
        case fill
        case checkedClick = "checked_click"
        case checkedFill = "checked_fill"
        case press
        case attachFiles = "attach_files"
        case repeatGroup = "repeat_group"
    }

    public let kind: Kind
    /// Relative path template (`/{{param}}`) for `.navigate`.
    public let pathTemplate: String?
    public let locator: SemanticLocator?
    /// Synchronous predicate on the resolved target, evaluated immediately before a confirmed write.
    public let targetCheckJS: String?
    /// Parameter name whose string value fills `.fill`, dynamic scroll count, multi-item `.click`, or `.repeatGroup` array iteration.
    public let paramName: String?
    /// Literal text for `.fill`, key name for `.press`, direction (`down`/`up`) for `.scroll`, or `press` for a
    /// `.checkedClick` that sends pointer and mouse down and up events before the click.
    public let value: String?
    public let count: Int?
    public let pages: Double?
    public let settleMs: Int?
    public let timeoutMs: Int?
    /// Optional parameter name checked before executing this step.
    public let whenParam: String?
    /// Expected string value for `whenParam` (case-insensitive) required to run this step.
    public let whenEquals: String?
    /// When `true`, skips this step unless one or more local attachments are supplied.
    public let onlyWhenAttachmentsPresent: Bool?
    /// When `true` on a `.click` step, suppresses native file-picker dialogs triggered by synthetic file-input clicks
    /// and captures the file input for a subsequent `.attachFiles` step.
    public let suppressFilePicker: Bool?
    /// Optional CSS selector (supporting `>>>` to pierce open shadow roots) that must match a visible element to run this step.
    public let whenSelectorPresent: String?
    /// Optional CSS selector (supporting `>>>` to pierce open shadow roots) that must NOT match any visible element to run this step.
    public let whenSelectorAbsent: String?
    /// Bounded child steps executed for each element of `paramName` when `kind == .repeatGroup` (no nested repeat groups).
    public let steps: [CapabilityUIStep]?
    /// Items one `.scroll` loads. With it, `paramName` names the wanted item count instead of the scroll count,
    /// and the step stops early once the list stops growing at its end.
    public let itemsPerScroll: Int?
    /// Items the page shows before the first scroll, subtracted from the wanted count (with `itemsPerScroll`).
    public let itemsOnLoad: Int?
    /// When `true`, a `.scroll` presents the hidden page as visible while it scrolls, for lists that load
    /// more only while the person could see them.
    public let appearVisible: Bool?

    public init(
        kind: Kind,
        pathTemplate: String? = nil,
        locator: SemanticLocator? = nil,
        targetCheckJS: String? = nil,
        paramName: String? = nil,
        value: String? = nil,
        count: Int? = nil,
        pages: Double? = nil,
        settleMs: Int? = nil,
        timeoutMs: Int? = nil,
        whenParam: String? = nil,
        whenEquals: String? = nil,
        onlyWhenAttachmentsPresent: Bool? = nil,
        suppressFilePicker: Bool? = nil,
        whenSelectorPresent: String? = nil,
        whenSelectorAbsent: String? = nil,
        steps: [CapabilityUIStep]? = nil,
        itemsPerScroll: Int? = nil,
        itemsOnLoad: Int? = nil,
        appearVisible: Bool? = nil
    ) {
        self.kind = kind
        self.pathTemplate = pathTemplate
        self.locator = locator
        self.targetCheckJS = targetCheckJS
        self.paramName = paramName
        self.value = value
        self.count = count
        self.pages = pages
        self.settleMs = settleMs
        self.timeoutMs = timeoutMs
        self.whenParam = whenParam
        self.whenEquals = whenEquals
        self.onlyWhenAttachmentsPresent = onlyWhenAttachmentsPresent
        self.suppressFilePicker = suppressFilePicker
        self.whenSelectorPresent = whenSelectorPresent
        self.whenSelectorAbsent = whenSelectorAbsent
        self.steps = steps
        self.itemsPerScroll = itemsPerScroll
        self.itemsOnLoad = itemsOnLoad
        self.appearVisible = appearVisible
    }
}

/// Conditional entry path selected when one or two optional parameters are supplied
/// (and optionally match expected values case-insensitively).
public struct CapabilityEntryPathRule: Codable, Equatable, Sendable {
    public let whenParamPresent: String
    public let whenParamEquals: String?
    public let whenAlsoParamPresent: String?
    public let whenAlsoParamEquals: String?
    public let pathTemplate: String

    public init(
        whenParamPresent: String,
        whenParamEquals: String? = nil,
        whenAlsoParamPresent: String? = nil,
        whenAlsoParamEquals: String? = nil,
        pathTemplate: String
    ) {
        self.whenParamPresent = whenParamPresent
        self.whenParamEquals = whenParamEquals
        self.whenAlsoParamPresent = whenAlsoParamPresent
        self.whenAlsoParamEquals = whenAlsoParamEquals
        self.pathTemplate = pathTemplate
    }

    private enum CodingKeys: String, CodingKey {
        case whenParamPresent, whenParamEquals, whenAlsoParamPresent, whenAlsoParamEquals, pathTemplate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.whenParamPresent = try c.decode(String.self, forKey: .whenParamPresent)
        self.whenParamEquals = try c.decodeIfPresent(String.self, forKey: .whenParamEquals)
        self.whenAlsoParamPresent = try c.decodeIfPresent(String.self, forKey: .whenAlsoParamPresent)
        self.whenAlsoParamEquals = try c.decodeIfPresent(String.self, forKey: .whenAlsoParamEquals)
        self.pathTemplate = try c.decode(String.self, forKey: .pathTemplate)
    }
}

/// Cryptographic metadata for an immutable local media attachment committed into a write plan.
public struct CapabilityAttachmentDigest: Codable, Equatable, Sendable {
    public let filename: String
    public let mimeType: String
    public let byteLength: Int
    public let sha256: String

    public init(filename: String, mimeType: String, byteLength: Int, sha256: String) {
        self.filename = filename
        self.mimeType = mimeType
        self.byteLength = byteLength
        self.sha256 = sha256
    }
}

/// Client-read local media attachment transported over RPC so the daemon never opens caller-supplied paths.
public struct CapabilityAttachment: Codable, Equatable, Sendable {
    public static let maxCount = 4
    public static let maxTotalRawBytes = 15 * 1024 * 1024
    public static let allowedMimeTypes: Set<String> = [
        "image/jpeg",
        "image/png",
        "image/webp",
        "image/gif",
        "video/mp4",
        "video/quicktime",
    ]

    public let filename: String
    public let mimeType: String
    public let byteLength: Int
    public let sha256: String
    public let dataBase64: String

    public init(
        filename: String,
        mimeType: String,
        byteLength: Int,
        sha256: String,
        dataBase64: String
    ) {
        self.filename = filename
        self.mimeType = mimeType
        self.byteLength = byteLength
        self.sha256 = sha256
        self.dataBase64 = dataBase64
    }

    public var digest: CapabilityAttachmentDigest {
        CapabilityAttachmentDigest(
            filename: filename,
            mimeType: mimeType,
            byteLength: byteLength,
            sha256: sha256
        )
    }

    public func validated() throws -> CapabilityAttachment {
        let cleanName = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(cleanName.utf8.count),
              !cleanName.contains("/"),
              !cleanName.contains("\\"),
              !cleanName.contains(".."),
              cleanName != ".",
              cleanName.unicodeScalars.allSatisfy({ scalar in
                  let cat = scalar.properties.generalCategory
                  return scalar.value >= 0x20
                      && scalar.value != 0x7F
                      && cat != .control
                      && cat != .format
                      && cat != .lineSeparator
                      && cat != .paragraphSeparator
                      && cat != .surrogate
                      && cat != .privateUse
                      && cat != .unassigned
              })
        else {
            throw SiteCapabilityProblem("Attachment filename '\(filename)' is invalid.")
        }
        let cleanMime = mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.allowedMimeTypes.contains(cleanMime) else {
            throw SiteCapabilityProblem(
                "Unsupported attachment MIME type '\(mimeType)'. Allowed: image/jpeg, image/png, image/webp, image/gif, video/mp4, video/quicktime."
            )
        }
        guard byteLength > 0, byteLength <= Self.maxTotalRawBytes else {
            throw SiteCapabilityProblem(
                "Attachment '\(cleanName)' size must be between 1 byte and \(Self.maxTotalRawBytes) bytes."
            )
        }
        guard let decoded = Data(base64Encoded: dataBase64, options: [.ignoreUnknownCharacters]),
              !decoded.isEmpty,
              decoded.count == byteLength
        else {
            throw SiteCapabilityProblem("Attachment '\(cleanName)' base64 payload does not match byteLength.")
        }
        guard Self.matchesMediaMagicBytes(decoded, mimeType: cleanMime) else {
            throw SiteCapabilityProblem(
                "Attachment '\(cleanName)' bytes do not match declared media type '\(cleanMime)'."
            )
        }
        let actualSha = SHA256.hash(data: decoded).map { String(format: "%02x", $0) }.joined()
        let expectedSha = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actualSha == expectedSha else {
            throw SiteCapabilityProblem("Attachment '\(cleanName)' SHA-256 digest does not match payload bytes.")
        }
        return CapabilityAttachment(
            filename: cleanName,
            mimeType: cleanMime,
            byteLength: decoded.count,
            sha256: actualSha,
            dataBase64: decoded.base64EncodedString()
        )
    }

    public static func matchesMediaMagicBytes(_ data: Data, mimeType: String) -> Bool {
        let bytes = [UInt8](data.prefix(16))
        switch mimeType {
        case "image/png":
            return bytes.count >= 8
                && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47
                && bytes[4] == 0x0D && bytes[5] == 0x0A && bytes[6] == 0x1A && bytes[7] == 0x0A
        case "image/jpeg":
            return bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF
        case "image/gif":
            guard bytes.count >= 6 else { return false }
            let header = String(bytes: bytes[0..<6], encoding: .ascii)
            return header == "GIF87a" || header == "GIF89a"
        case "image/webp":
            guard bytes.count >= 12 else { return false }
            let riff = String(bytes: bytes[0..<4], encoding: .ascii)
            let webp = String(bytes: bytes[8..<12], encoding: .ascii)
            return riff == "RIFF" && webp == "WEBP"
        case "video/mp4":
            guard bytes.count >= 8 else { return false }
            return String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp"
        case "video/quicktime":
            guard bytes.count >= 8 else { return false }
            let atom = String(bytes: bytes[4..<8], encoding: .ascii)
            return atom == "ftyp" || atom == "wide" || atom == "moov" || atom == "mdat" || atom == "free" || atom == "skip" || atom == "pnot"
        default:
            return false
        }
    }

    public static func validateBatch(_ raw: [CapabilityAttachment]) throws -> [CapabilityAttachment] {
        guard raw.count <= maxCount else {
            throw SiteCapabilityProblem("At most \(maxCount) attachments are allowed per write request.")
        }
        var totalBytes = 0
        var validated: [CapabilityAttachment] = []
        validated.reserveCapacity(raw.count)
        for item in raw {
            let clean = try item.validated()
            totalBytes += clean.byteLength
            guard totalBytes <= maxTotalRawBytes else {
                throw SiteCapabilityProblem(
                    "Total attachment size exceeds the \(maxTotalRawBytes / (1024 * 1024)) MiB limit."
                )
            }
            validated.append(clean)
        }
        return validated
    }
}

/// Declarative manifest (`manifest.json`) for a site capability package.
public struct CapabilityManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: CapabilityId
    /// Optional cross-platform archetype tag (for example `social.feed.read` or `social.dm.send`).
    public let archetype: String?
    public let summary: String
    public let allowedOrigins: [String]
    /// Default relative path template opened when acquiring or navigating a tab (for example `/home`).
    public let entryPathTemplate: String?
    /// Optional parameter-driven entry path overrides evaluated before `entryPathTemplate`.
    public let entryPathRules: [CapabilityEntryPathRule]
    public let safety: CapabilitySafety
    public let subjectProbe: SubjectProbeSpec?
    public let parameters: [CapabilityParamSpec]
    /// Optional W3C WebMCP (`navigator.modelContext`) tool name at Rung 0.
    public let rung0ToolName: String?
    public let rung1: Rung1Spec?
    public let rung2Steps: [CapabilityUIStep]
    /// Isolated-world JavaScript body returning a JSON-serializable raw DOM slice for `project_dom`.
    public let rung2DomExtractorJS: String?
    /// Optional isolated-world JavaScript body evaluated before preparing or dispatching a `writeConfirmed` write (`verify_preflight`).
    public let writePreflightDomJS: String?
    /// Isolated-world JavaScript body returning readback evidence after a `writeConfirmed` dispatch.
    public let writeReadbackDomJS: String?
    /// Whether this `writeConfirmed` capability accepts local media attachments (`--attach`).
    public let allowsAttachments: Bool
    /// Same-origin path prefixes of a read whose 401 and 403 responses never stop it. Use one only for a
    /// page service that refuses every request in this browser, such as TikTok's web messaging. A 429,
    /// `Retry-After`, or refusal from the operation's own endpoints still stops the read.
    public let ignoredRefusalPaths: [String]

    public init(
        schemaVersion: Int = CapabilityManifest.currentSchemaVersion,
        id: CapabilityId,
        archetype: String? = nil,
        summary: String,
        allowedOrigins: [String],
        entryPathTemplate: String? = nil,
        entryPathRules: [CapabilityEntryPathRule] = [],
        safety: CapabilitySafety,
        subjectProbe: SubjectProbeSpec? = nil,
        parameters: [CapabilityParamSpec] = [],
        rung0ToolName: String? = nil,
        rung1: Rung1Spec? = nil,
        rung2Steps: [CapabilityUIStep] = [],
        rung2DomExtractorJS: String? = nil,
        writePreflightDomJS: String? = nil,
        writeReadbackDomJS: String? = nil,
        allowsAttachments: Bool = false,
        ignoredRefusalPaths: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.archetype = archetype
        self.summary = summary
        self.allowedOrigins = allowedOrigins
        self.entryPathTemplate = entryPathTemplate
        self.entryPathRules = entryPathRules
        self.safety = safety
        self.subjectProbe = subjectProbe
        self.parameters = parameters
        self.rung0ToolName = rung0ToolName
        self.rung1 = rung1
        self.rung2Steps = rung2Steps
        self.rung2DomExtractorJS = rung2DomExtractorJS
        self.writePreflightDomJS = writePreflightDomJS
        self.writeReadbackDomJS = writeReadbackDomJS
        self.allowsAttachments = allowsAttachments
        self.ignoredRefusalPaths = ignoredRefusalPaths
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, archetype, summary, allowedOrigins, entryPathTemplate, entryPathRules, safety, subjectProbe
        case parameters, rung0ToolName, rung1, rung2Steps, rung2DomExtractorJS
        case writePreflightDomJS, writeReadbackDomJS, allowsAttachments, ignoredRefusalPaths
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.id = try c.decode(CapabilityId.self, forKey: .id)
        self.archetype = try c.decodeIfPresent(String.self, forKey: .archetype)
        self.summary = try c.decode(String.self, forKey: .summary)
        self.allowedOrigins = try c.decode([String].self, forKey: .allowedOrigins)
        self.entryPathTemplate = try c.decodeIfPresent(String.self, forKey: .entryPathTemplate)
        self.entryPathRules = try c.decodeIfPresent([CapabilityEntryPathRule].self, forKey: .entryPathRules) ?? []
        self.safety = try c.decode(CapabilitySafety.self, forKey: .safety)
        self.subjectProbe = try c.decodeIfPresent(SubjectProbeSpec.self, forKey: .subjectProbe)
        self.parameters = try c.decodeIfPresent([CapabilityParamSpec].self, forKey: .parameters) ?? []
        self.rung0ToolName = try c.decodeIfPresent(String.self, forKey: .rung0ToolName)
        self.rung1 = try c.decodeIfPresent(Rung1Spec.self, forKey: .rung1)
        self.rung2Steps = try c.decodeIfPresent([CapabilityUIStep].self, forKey: .rung2Steps) ?? []
        self.rung2DomExtractorJS = try c.decodeIfPresent(String.self, forKey: .rung2DomExtractorJS)
        self.writePreflightDomJS = try c.decodeIfPresent(String.self, forKey: .writePreflightDomJS)
        self.writeReadbackDomJS = try c.decodeIfPresent(String.self, forKey: .writeReadbackDomJS)
        self.allowsAttachments = try c.decodeIfPresent(Bool.self, forKey: .allowsAttachments) ?? false
        self.ignoredRefusalPaths = try c.decodeIfPresent([String].self, forKey: .ignoredRefusalPaths) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(archetype, forKey: .archetype)
        try c.encode(summary, forKey: .summary)
        try c.encode(allowedOrigins, forKey: .allowedOrigins)
        try c.encodeIfPresent(entryPathTemplate, forKey: .entryPathTemplate)
        try c.encode(entryPathRules, forKey: .entryPathRules)
        try c.encode(safety, forKey: .safety)
        try c.encodeIfPresent(subjectProbe, forKey: .subjectProbe)
        try c.encode(parameters, forKey: .parameters)
        try c.encodeIfPresent(rung0ToolName, forKey: .rung0ToolName)
        try c.encodeIfPresent(rung1, forKey: .rung1)
        try c.encode(rung2Steps, forKey: .rung2Steps)
        try c.encodeIfPresent(rung2DomExtractorJS, forKey: .rung2DomExtractorJS)
        try c.encodeIfPresent(writePreflightDomJS, forKey: .writePreflightDomJS)
        try c.encodeIfPresent(writeReadbackDomJS, forKey: .writeReadbackDomJS)
        try c.encode(allowsAttachments, forKey: .allowsAttachments)
        // Older manifests and their digests stay byte-identical without the field.
        if !ignoredRefusalPaths.isEmpty { try c.encode(ignoredRefusalPaths, forKey: .ignoredRefusalPaths) }
    }

    public var supportedRungs: [CapabilityRung] {
        var rungs: [CapabilityRung] = []
        if let rung0ToolName, !rung0ToolName.isEmpty {
            rungs.append(.webMCP)
        }
        if let rung1 {
            if !rung1.tapUrlSubstrings.isEmpty {
                rungs.append(.networkTap)
            }
            if rung1.warmFetchEnabled {
                rungs.append(.warmFetch)
            }
        }
        if !rung2Steps.isEmpty || (rung2DomExtractorJS?.isEmpty == false) {
            rungs.append(.uiMacro)
        }
        rungs.append(.handoff)
        return rungs
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw SiteCapabilityProblem("Unsupported capability schemaVersion \(schemaVersion); expected \(Self.currentSchemaVersion).")
        }
        if let archetype {
            guard Self.isValidArchetype(archetype) else {
                throw SiteCapabilityProblem("Capability '\(id)' archetype '\(archetype)' must have 3 or 4 lowercase dot-separated ASCII segments.")
            }
        }
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...280).contains(trimmedSummary.utf8.count) else {
            throw SiteCapabilityProblem("Capability '\(id)' needs a summary between 4 and 280 bytes.")
        }
        guard (1...8).contains(allowedOrigins.count) else {
            throw SiteCapabilityProblem("Capability '\(id)' must declare between 1 and 8 allowed origins.")
        }
        for rawOrigin in allowedOrigins {
            guard let url = URL(string: rawOrigin),
                  let normalized = try? LearnedWorkflow.origin(of: url),
                  normalized == rawOrigin
            else {
                throw SiteCapabilityProblem("Allowed origin '\(rawOrigin)' on '\(id)' must be a normalized http(s)://host[:port] origin.")
            }
        }
        if let entryPathTemplate, !entryPathTemplate.isEmpty {
            guard Self.isSafeRelativePathTemplate(entryPathTemplate), entryPathTemplate.utf8.count <= 512 else {
                throw SiteCapabilityProblem("entryPathTemplate on '\(id)' must be a safe relative path starting with '/'.")
            }
        }
        guard entryPathRules.count <= 16 else {
            throw SiteCapabilityProblem("Capability '\(id)' exceeds the 16-entry entryPathRules ceiling.")
        }
        for rule in entryPathRules {
            guard !rule.whenParamPresent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  Self.isSafeRelativePathTemplate(rule.pathTemplate),
                  rule.pathTemplate.utf8.count <= 512
            else {
                throw SiteCapabilityProblem("entryPathRule on '\(id)' needs a parameter name and safe relative pathTemplate starting with '/'.")
            }
            if let alsoParam = rule.whenAlsoParamPresent {
                guard !alsoParam.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw SiteCapabilityProblem("entryPathRule on '\(id)' cannot specify an empty whenAlsoParamPresent.")
                }
            } else if rule.whenAlsoParamEquals != nil {
                throw SiteCapabilityProblem("entryPathRule on '\(id)' requires whenAlsoParamPresent whenever whenAlsoParamEquals is set.")
            }
        }
        if !ignoredRefusalPaths.isEmpty {
            guard safety == .read, ignoredRefusalPaths.count <= 8 else {
                throw SiteCapabilityProblem("Only a read on '\(id)' can ignore refusals, from at most 8 path prefixes.")
            }
            let entries = [entryPathTemplate].compactMap { $0 } + entryPathRules.map(\.pathTemplate)
            for prefix in ignoredRefusalPaths {
                if let problem = CapabilityRefusalPaths.problem(
                    prefix, tapUrlSubstrings: rung1?.tapUrlSubstrings ?? [], entryPathTemplates: entries
                ) {
                    throw SiteCapabilityProblem("Ignored refusal path '\(prefix)' on '\(id)' \(problem).")
                }
            }
        }
        if let subjectProbe {
            if subjectProbe.viewerIdSelector != nil || subjectProbe.viewerIdAttribute != nil {
                guard subjectProbe.cookieName == nil else {
                    throw SiteCapabilityProblem("Choose either a viewer ID or a cookie to identify the account on '\(id)'.")
                }
                guard let selector = subjectProbe.viewerIdSelector, selector.utf8.count <= 1_024,
                      !selector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      selector.rangeOfCharacter(from: .controlCharacters) == nil,
                      let attribute = subjectProbe.viewerIdAttribute, attribute.utf8.count <= 128,
                      attribute.range(of: #"^[A-Za-z_][A-Za-z0-9_.:-]*\z"#, options: .regularExpression) != nil else {
                    throw SiteCapabilityProblem("Set viewerIdSelector to a CSS selector of up to 1024 bytes and viewerIdAttribute to an attribute name of up to 128 bytes on '\(id)'.")
                }
            }
            if subjectProbe.viewerIdStorageKey != nil || subjectProbe.viewerIdStoragePattern != nil {
                guard subjectProbe.cookieName == nil, subjectProbe.viewerIdSelector == nil, subjectProbe.viewerIdAttribute == nil else {
                    throw SiteCapabilityProblem("Choose one source for the account ID on '\(id)': a cookie, a page element, or stored data.")
                }
                guard let key = subjectProbe.viewerIdStorageKey, (1...128).contains(key.utf8.count),
                      key.rangeOfCharacter(from: .controlCharacters) == nil,
                      let pattern = subjectProbe.viewerIdStoragePattern, (1...256).contains(pattern.utf8.count),
                      pattern.rangeOfCharacter(from: .controlCharacters) == nil,
                      let expression = try? NSRegularExpression(pattern: pattern), expression.numberOfCaptureGroups == 1 else {
                    throw SiteCapabilityProblem("Set viewerIdStorageKey to a storage key of up to 128 bytes and viewerIdStoragePattern to a pattern of up to 256 bytes with one capture group on '\(id)'.")
                }
            }
            guard subjectProbe.signedOutOrigins.count <= 8 else {
                throw SiteCapabilityProblem("Capability '\(id)' exceeds the 8-origin signedOutOrigins ceiling.")
            }
            for rawOrigin in subjectProbe.signedOutOrigins {
                guard let url = URL(string: rawOrigin),
                      let normalized = try? LearnedWorkflow.origin(of: url),
                      normalized == rawOrigin
                else {
                    throw SiteCapabilityProblem("Signed-out origin '\(rawOrigin)' on '\(id)' must be a normalized http(s)://host[:port] origin.")
                }
            }
        }
        if let rung1 {
            guard rung1.allowedApiOrigins.count <= 8 else {
                throw SiteCapabilityProblem("Capability '\(id)' exceeds the 8-origin allowedApiOrigins ceiling.")
            }
            let requiresHTTPS = allowedOrigins.allSatisfy { $0.hasPrefix("https://") }
            for rawApiOrigin in rung1.allowedApiOrigins {
                guard let url = URL(string: rawApiOrigin),
                      let normalized = try? LearnedWorkflow.origin(of: url),
                      normalized == rawApiOrigin
                else {
                    throw SiteCapabilityProblem("Allowed API origin '\(rawApiOrigin)' on '\(id)' must be a normalized http(s)://host[:port] origin.")
                }
                if requiresHTTPS, !normalized.hasPrefix("https://") {
                    throw SiteCapabilityProblem("Allowed API origin '\(rawApiOrigin)' on '\(id)' cannot downgrade HTTPS to HTTP.")
                }
                let matchesAllowedSite = allowedOrigins.contains { baseOrigin in
                    SiteCapabilityOriginPolicy.isSameSiteOrLoopback(
                        baseOrigin: baseOrigin,
                        candidateOrigin: normalized
                    )
                }
                guard matchesAllowedSite else {
                    throw SiteCapabilityProblem("Allowed API origin '\(rawApiOrigin)' on '\(id)' must be same-site or sibling loopback with an origin in allowedOrigins.")
                }
            }
            guard (0...15_000).contains(rung1.tapWaitMs) else {
                throw SiteCapabilityProblem("rung1.tapWaitMs on '\(id)' must be between 0 and 15000.")
            }
            guard rung1.tapPreSteps.count <= 16 else {
                throw SiteCapabilityProblem("Capability '\(id)' exceeds the 16-step tapPreSteps ceiling.")
            }
            guard rung1.tapBodySubstrings.count <= 8,
                  rung1.tapBodySubstrings.allSatisfy({ (1...128).contains($0.utf8.count) }),
                  rung1.tapBodySubstrings.isEmpty || !rung1.tapUrlSubstrings.isEmpty
            else {
                throw SiteCapabilityProblem("rung1.tapBodySubstrings on '\(id)' needs tapUrlSubstrings and up to 8 entries of 1 to 128 bytes.")
            }
        }
        let paramNames = parameters.map(\.name)
        guard Set(paramNames).count == paramNames.count else {
            throw SiteCapabilityProblem("Capability '\(id)' has duplicate parameter names.")
        }
        let parametersByName = Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0) })
        for param in parameters {
            guard (1...48).contains(param.name.utf8.count),
                  param.name.utf8.allSatisfy({ (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 95 })
            else {
                throw SiteCapabilityProblem("Parameter name '\(param.name)' on '\(id)' must be alphanumeric or underscore.")
            }
            if let allowedValues = param.allowedValues {
                guard param.type == .string || param.type == .array else {
                    throw SiteCapabilityProblem("Parameter '\(param.name)' on '\(id)' can declare allowedValues only for string or array parameters.")
                }
                guard (1...64).contains(allowedValues.count) else {
                    throw SiteCapabilityProblem("Parameter '\(param.name)' on '\(id)' allowedValues must contain between 1 and 64 entries.")
                }
                var seenLower: Set<String> = []
                for candidate in allowedValues {
                    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard trimmed == candidate, (1...64).contains(candidate.utf8.count), seenLower.insert(candidate.lowercased()).inserted else {
                        throw SiteCapabilityProblem("Parameter '\(param.name)' on '\(id)' has invalid or duplicate allowedValues entry '\(candidate)'.")
                    }
                }
                if let defaultValue = param.defaultValue, param.type == .string {
                    guard case .string(let defStr) = defaultValue,
                          allowedValues.contains(where: { $0.caseInsensitiveCompare(defStr) == .orderedSame })
                    else {
                        throw SiteCapabilityProblem("Default value for parameter '\(param.name)' on '\(id)' must be in allowedValues.")
                    }
                }
            }
            if let defaultValue = param.defaultValue, param.type == .array {
                guard case .array(let items) = defaultValue, items.count <= 50 else {
                    throw SiteCapabilityProblem("Default value for array parameter '\(param.name)' on '\(id)' must be an array of at most 50 strings.")
                }
                for item in items {
                    guard case .string(let itemStr) = item else {
                        throw SiteCapabilityProblem("Default value for array parameter '\(param.name)' on '\(id)' must contain only strings.")
                    }
                    if let allowedValues = param.allowedValues {
                        let trimmed = itemStr.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard allowedValues.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
                            throw SiteCapabilityProblem("Default array element '\(itemStr)' for parameter '\(param.name)' on '\(id)' must be in allowedValues.")
                        }
                    }
                }
            }
        }
        if let rung1 {
            for step in rung1.tapPreSteps {
                try Self.validateStep(step, capability: id, parametersByName: parametersByName)
            }
        }
        let hasExecutableRung = (rung0ToolName?.isEmpty == false)
            || (rung1 != nil && (!rung1!.tapUrlSubstrings.isEmpty || rung1!.warmFetchEnabled))
            || !rung2Steps.isEmpty
            || (rung2DomExtractorJS?.isEmpty == false)
        guard hasExecutableRung else {
            throw SiteCapabilityProblem("Capability '\(id)' must configure at least one executable rung.")
        }
        guard rung2Steps.count <= 32 else {
            throw SiteCapabilityProblem("Capability '\(id)' exceeds the 32-step UI macro ceiling.")
        }
        for step in rung2Steps {
            try Self.validateStep(
                step, capability: id, parametersByName: parametersByName, allowChecked: safety == .writeConfirmed
            )
        }
    }

    public static func isValidArchetype(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == raw, (5...96).contains(raw.utf8.count) else {
            return false
        }
        let segments = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard (3...4).contains(segments.count) else {
            return false
        }
        return segments.allSatisfy { segment in
            guard (1...32).contains(segment.utf8.count),
                  let first = segment.utf8.first,
                  (97...122).contains(first)
            else {
                return false
            }
            return segment.utf8.allSatisfy { byte in
                (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
            }
        }
    }

    private static func validateStep(
        _ step: CapabilityUIStep,
        capability id: CapabilityId,
        parametersByName: [String: CapabilityParamSpec],
        allowRepeatGroup: Bool = true,
        allowChecked: Bool = false
    ) throws {
        if step.targetCheckJS != nil, step.kind != .checkedClick && step.kind != .checkedFill {
            throw SiteCapabilityProblem("Only checked clicks and fills can specify targetCheckJS on '\(id)'.")
        }
        if step.kind != .scroll, step.itemsPerScroll != nil || step.itemsOnLoad != nil || step.appearVisible != nil {
            throw SiteCapabilityProblem("Only scroll steps can set itemsPerScroll, itemsOnLoad, or appearVisible on '\(id)'.")
        }
        if step.itemsOnLoad != nil, step.itemsPerScroll == nil {
            throw SiteCapabilityProblem("A scroll step on '\(id)' can set itemsOnLoad only with itemsPerScroll.")
        }
        if let perScroll = step.itemsPerScroll {
            guard (1...100).contains(perScroll), (0...1_000).contains(step.itemsOnLoad ?? 0),
                  let name = step.paramName, parametersByName[name]?.type == .integer
            else {
                throw SiteCapabilityProblem(
                    "A scroll step with itemsPerScroll on '\(id)' needs 1 to 100 items a scroll, at most 1000 items on load, and an integer paramName."
                )
            }
        }
        if let matchIndex = step.locator?.matchIndex {
            guard SemanticLocator.isValidMatchIndex(matchIndex) else {
                throw SiteCapabilityProblem(
                    "SemanticLocator matchIndex '\(matchIndex)' on '\(id)' must be 'last', an integer 0..99, '{{index}}', or '{{index1}}'."
                )
            }
            if matchIndex.contains("{{"), allowRepeatGroup {
                throw SiteCapabilityProblem(
                    "SemanticLocator matchIndex '\(matchIndex)' on '\(id)' can use repeat placeholders only inside a repeat_group."
                )
            }
        }
        if [.waitFor, .click, .fill, .press, .attachFiles, .checkedClick, .checkedFill].contains(step.kind),
           step.locator?.cssSelector?.contains(">>>") == true {
            throw SiteCapabilityProblem(
                "A cssSelector on '\(id)' cannot cross a shadow root. Put the hosts and '>>>' in scopeSelector."
            )
        }
        if let scope = step.locator?.scopeSelector, scope.contains(">>>"),
           scope.range(of: #"(^|,)\s*>>>|>>>\s*($|,|>|\+|~)"#, options: .regularExpression) != nil {
            throw SiteCapabilityProblem("A scopeSelector on '\(id)' needs a selector on both sides of each '>>>', starting with a compound selector.")
        }
        switch step.kind {
        case .navigate:
            guard allowRepeatGroup else {
                throw SiteCapabilityProblem("Navigate UI step is not permitted inside a repeat_group on '\(id)'.")
            }
            guard let path = step.pathTemplate, Self.isSafeRelativePathTemplate(path), path.utf8.count <= 512 else {
                throw SiteCapabilityProblem("Navigate UI step on '\(id)' needs a safe relative pathTemplate starting with '/'.")
            }
        case .checkedClick, .checkedFill:
            func hasText(_ value: String?) -> Bool {
                value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            }
            guard allowChecked, allowRepeatGroup, step.suppressFilePicker != true,
                  let script = step.targetCheckJS, hasText(script), script.utf8.count <= 16_384,
                  let locator = step.locator, hasText(locator.scopeSelector), locator.matchIndex == nil,
                  [locator.testId, locator.elementId, locator.ariaLabel, locator.placeholder].allSatisfy({ $0 == nil }),
                  (hasText(locator.cssSelector) && locator.role == nil && locator.name == nil) ||
                      (locator.cssSelector == nil && hasText(locator.role) && hasText(locator.name)),
                  step.kind == .checkedFill ? hasText(step.paramName) || step.value != nil
                      : step.paramName == nil && (step.value == nil || step.value == "press")
            else {
                throw SiteCapabilityProblem("A checked action on '\(id)' needs a confirmed write, a scoped locator, and a target check up to 16 KiB.")
            }
        case .click:
            guard step.locator?.isNonEmpty == true else {
                throw SiteCapabilityProblem("UI step '\(step.kind.rawValue)' on '\(id)' needs a non-empty SemanticLocator.")
            }
            if !allowRepeatGroup, step.paramName != nil {
                throw SiteCapabilityProblem("Multi-item click step with paramName is not permitted inside a repeat_group on '\(id)'.")
            }
        case .fill, .waitFor, .attachFiles:
            guard step.locator?.isNonEmpty == true else {
                throw SiteCapabilityProblem("UI step '\(step.kind.rawValue)' on '\(id)' needs a non-empty SemanticLocator.")
            }
        case .scroll, .press:
            break
        case .repeatGroup:
            guard allowRepeatGroup else {
                throw SiteCapabilityProblem("Nested repeat_group UI steps are not permitted on '\(id)'.")
            }
            guard let rawParam = step.paramName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  (1...48).contains(rawParam.utf8.count),
                  rawParam.utf8.allSatisfy({ (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 95 })
            else {
                throw SiteCapabilityProblem("repeat_group UI step on '\(id)' needs a valid alphanumeric/underscore paramName.")
            }
            guard let declared = parametersByName[rawParam], declared.type == .array else {
                throw SiteCapabilityProblem("repeat_group UI step on '\(id)' must reference a declared array parameter '\(rawParam)'.")
            }
            guard let childSteps = step.steps, (1...8).contains(childSteps.count) else {
                throw SiteCapabilityProblem("repeat_group UI step on '\(id)' needs between 1 and 8 child steps.")
            }
            for child in childSteps {
                try Self.validateStep(child, capability: id, parametersByName: parametersByName, allowRepeatGroup: false)
            }
        }
    }

    public static func isSafeRelativePathTemplate(_ path: String) -> Bool {
        guard path.hasPrefix("/"),
              !path.hasPrefix("//"),
              !path.contains("\\"),
              !path.contains("://"),
              path.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
        else {
            return false
        }
        let pathOnly = String(path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(path))
        if pathOnly.contains("..") || pathOnly.lowercased().contains("%2e") {
            return false
        }
        return !pathOnly.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }
}

/// Offline replay fixture verifying `project.js` against captured network or DOM slices without live network access.
public struct CapabilityFixture: Codable, Equatable, Sendable {
    public let name: String
    /// `"project_network"`, `"project_dom"`, `"build_fetch"`, or `"verify_readback"`.
    public let mode: String
    public let params: [String: JSONValue]
    public let rawPayload: JSONValue
    public let expectedInspectedCount: Int?
    public let expectedOutput: JSONValue

    public init(
        name: String,
        mode: String,
        params: [String: JSONValue] = [:],
        rawPayload: JSONValue,
        expectedInspectedCount: Int? = nil,
        expectedOutput: JSONValue
    ) {
        self.name = name
        self.mode = mode
        self.params = params
        self.rawPayload = rawPayload
        self.expectedInspectedCount = expectedInspectedCount
        self.expectedOutput = expectedOutput
    }

    private enum CodingKeys: String, CodingKey {
        case name, mode, params, rawPayload, expectedInspectedCount, expectedOutput
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.mode = try c.decode(String.self, forKey: .mode)
        self.params = try c.decodeIfPresent([String: JSONValue].self, forKey: .params) ?? [:]
        self.rawPayload = try c.decode(JSONValue.self, forKey: .rawPayload)
        self.expectedInspectedCount = try c.decodeIfPresent(Int.self, forKey: .expectedInspectedCount)
        self.expectedOutput = try c.decode(JSONValue.self, forKey: .expectedOutput)
    }
}

/// Complete capability bundle (`manifest.json` + QuickJS `project.js` + offline `fixtures`).
public struct CapabilityPackage: Codable, Equatable, Sendable {
    static let maxManifestBytes = 2 * 1024 * 1024
    static let maxFixtureBytes = 4 * 1024 * 1024

    public let manifest: CapabilityManifest
    public let moduleSource: String
    public let fixtures: [CapabilityFixture]
    public let source: CapabilitySource
    public let revisionDigest: String

    public init(
        manifest: CapabilityManifest,
        moduleSource: String,
        fixtures: [CapabilityFixture],
        source: CapabilitySource = .userInstalled
    ) throws {
        try manifest.validate()
        guard !moduleSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              moduleSource.utf8.count <= EngramSandbox.maxModuleBytes
        else {
            throw SiteCapabilityProblem("Capability '\(manifest.id)' moduleSource must be non-empty and at most \(EngramSandbox.maxModuleBytes) bytes.")
        }
        self.manifest = manifest
        self.moduleSource = moduleSource
        self.fixtures = fixtures
        self.source = source
        self.revisionDigest = try Self.computeDigest(manifest: manifest, moduleSource: moduleSource)
    }

    public static func computeDigest(manifest: CapabilityManifest, moduleSource: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let manifestBytes = try encoder.encode(manifest)
        var hasher = SHA256()
        hasher.update(data: manifestBytes)
        hasher.update(data: Data([0]))
        hasher.update(data: Data(moduleSource.utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public var summary: CapabilitySummary {
        CapabilitySummary(
            id: manifest.id,
            archetype: manifest.archetype,
            summary: manifest.summary,
            allowedOrigins: manifest.allowedOrigins,
            safety: manifest.safety,
            source: source,
            rungs: manifest.supportedRungs,
            fixtureCount: fixtures.count,
            revisionDigest: revisionDigest
        )
    }

    /// Loads a 3-file capability directory (`manifest.json`, `project.js`, and `fixtures.json` or `fixtures/*.json`).
    public static func loadFromDirectory(
        _ directoryURL: URL,
        source: CapabilitySource = .userInstalled
    ) throws -> CapabilityPackage {
        let dirValues = try? directoryURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard dirValues?.isSymbolicLink != true, dirValues?.isDirectory == true else {
            throw SiteCapabilityProblem("Capability directory '\(directoryURL.lastPathComponent)' must be a regular directory (symlinks are refused).")
        }

        func readSafeRegularFile(_ url: URL, label: String, maxBytes: Int) throws -> Data {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            } catch {
                throw SiteCapabilityProblem("Cannot inspect '\(label)': \(error.localizedDescription)")
            }
            guard values.isSymbolicLink != true, values.isRegularFile == true else {
                throw SiteCapabilityProblem("Capability file '\(label)' must be a regular file (symlinks are refused).")
            }
            if let size = values.fileSize, size > maxBytes {
                throw SiteCapabilityProblem("Capability file '\(label)' exceeds the \(maxBytes)-byte ceiling.")
            }
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw SiteCapabilityProblem("Cannot read '\(label)': \(error.localizedDescription)")
            }
            guard data.count <= maxBytes else {
                throw SiteCapabilityProblem("Capability file '\(label)' exceeds the \(maxBytes)-byte ceiling.")
            }
            return data
        }

        let manifestURL = directoryURL.appendingPathComponent("manifest.json", isDirectory: false)
        let moduleURL = directoryURL.appendingPathComponent("project.js", isDirectory: false)
        let fixturesURL = directoryURL.appendingPathComponent("fixtures.json", isDirectory: false)

        let manifestData = try readSafeRegularFile(manifestURL, label: manifestURL.path, maxBytes: maxManifestBytes)
        let manifest: CapabilityManifest
        do {
            manifest = try JSONDecoder().decode(CapabilityManifest.self, from: manifestData)
        } catch {
            throw SiteCapabilityProblem("Invalid manifest.json in '\(directoryURL.lastPathComponent)': \(error.localizedDescription)")
        }

        let moduleData = try readSafeRegularFile(moduleURL, label: moduleURL.path, maxBytes: EngramSandbox.maxModuleBytes)
        guard let moduleSource = String(data: moduleData, encoding: .utf8) else {
            throw SiteCapabilityProblem("Capability module '\(moduleURL.path)' must be valid UTF-8.")
        }

        var fixtures: [CapabilityFixture] = []
        if FileManager.default.fileExists(atPath: fixturesURL.path) {
            let fixData = try readSafeRegularFile(fixturesURL, label: fixturesURL.path, maxBytes: maxFixtureBytes)
            do {
                fixtures = try JSONDecoder().decode([CapabilityFixture].self, from: fixData)
            } catch {
                throw SiteCapabilityProblem("Invalid fixtures.json in '\(directoryURL.lastPathComponent)': \(error.localizedDescription)")
            }
        } else {
            let subDir = directoryURL.appendingPathComponent("fixtures", isDirectory: true)
            let subVals = try? subDir.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if subVals?.isSymbolicLink == true {
                throw SiteCapabilityProblem("Fixtures directory in '\(directoryURL.lastPathComponent)' must not be a symbolic link.")
            }
            if subVals?.isDirectory == true,
               let files = try? FileManager.default.contentsOfDirectory(at: subDir, includingPropertiesForKeys: nil)
            {
                for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let data = try readSafeRegularFile(file, label: file.path, maxBytes: maxFixtureBytes)
                    if let single = try? JSONDecoder().decode(CapabilityFixture.self, from: data) {
                        fixtures.append(single)
                    } else {
                        do {
                            let list = try JSONDecoder().decode([CapabilityFixture].self, from: data)
                            fixtures.append(contentsOf: list)
                        } catch {
                            throw SiteCapabilityProblem("Invalid fixture file '\(file.lastPathComponent)' in '\(directoryURL.lastPathComponent)': \(error.localizedDescription)")
                        }
                    }
                }
            }
        }

        return try CapabilityPackage(
            manifest: manifest,
            moduleSource: moduleSource,
            fixtures: fixtures,
            source: source
        )
    }
}

/// Compact listing item returned by `vapor-browser op list`.
public struct CapabilitySummary: Codable, Equatable, Sendable {
    public let id: CapabilityId
    public let archetype: String?
    public let summary: String
    public let allowedOrigins: [String]
    public let safety: CapabilitySafety
    public let source: CapabilitySource
    public let rungs: [CapabilityRung]
    public let fixtureCount: Int
    public let revisionDigest: String

    public init(
        id: CapabilityId,
        archetype: String? = nil,
        summary: String,
        allowedOrigins: [String],
        safety: CapabilitySafety,
        source: CapabilitySource,
        rungs: [CapabilityRung],
        fixtureCount: Int,
        revisionDigest: String
    ) {
        self.id = id
        self.archetype = archetype
        self.summary = summary
        self.allowedOrigins = allowedOrigins
        self.safety = safety
        self.source = source
        self.rungs = rungs
        self.fixtureCount = fixtureCount
        self.revisionDigest = revisionDigest
    }

    private enum CodingKeys: String, CodingKey {
        case id, archetype, summary, allowedOrigins, safety, source, rungs, fixtureCount, revisionDigest
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(CapabilityId.self, forKey: .id)
        self.archetype = try c.decodeIfPresent(String.self, forKey: .archetype)
        self.summary = try c.decode(String.self, forKey: .summary)
        self.allowedOrigins = try c.decode([String].self, forKey: .allowedOrigins)
        self.safety = try c.decode(CapabilitySafety.self, forKey: .safety)
        self.source = try c.decode(CapabilitySource.self, forKey: .source)
        self.rungs = try c.decode([CapabilityRung].self, forKey: .rungs)
        self.fixtureCount = try c.decode(Int.self, forKey: .fixtureCount)
        self.revisionDigest = try c.decode(String.self, forKey: .revisionDigest)
    }
}

/// Outcome of grading a single offline fixture through `EngramSandbox`.
public struct CapabilityFixtureResult: Codable, Equatable, Sendable {
    public let name: String
    public let mode: String
    public let passed: Bool
    public let detail: String?

    public init(name: String, mode: String, passed: Bool, detail: String? = nil) {
        self.name = name
        self.mode = mode
        self.passed = passed
        self.detail = detail
    }
}

/// Full offline grading report returned by `vapor-browser op test`.
public struct CapabilityGradeReport: Codable, Equatable, Sendable {
    public let id: CapabilityId
    public let revisionDigest: String
    public let passed: Bool
    public let totalFixtures: Int
    public let passedFixtures: Int
    public let results: [CapabilityFixtureResult]

    public init(
        id: CapabilityId,
        revisionDigest: String,
        passed: Bool,
        totalFixtures: Int,
        passedFixtures: Int,
        results: [CapabilityFixtureResult]
    ) {
        self.id = id
        self.revisionDigest = revisionDigest
        self.passed = passed
        self.totalFixtures = totalFixtures
        self.passedFixtures = passedFixtures
        self.results = results
    }
}

/// Same-origin or same-site API JSON response captured passively by `WebKitNetworkTap` (zero request headers or cookies stored).
public struct NetworkTapExchange: Codable, Equatable, Sendable {
    /// Maximum per-response body size buffered by `WebKitNetworkTap` (2 MiB).
    public static let maxBodyBytes = 2_097_152
    /// Maximum cumulative response bytes buffered across one tab's ring buffer (8 MiB).
    public static let maxTotalBufferBytes = 8_388_608
    /// Largest set of response bodies one tap read hands to its projector.
    public static let maxBatchBytes = 3_400_000

    public let sequence: UInt64
    public let timestampMs: UInt64
    public let url: String
    public let method: String
    public let status: Int
    public let mimeType: String
    public let responseBody: String
    public let retryAfterMs: UInt64?

    public init(
        sequence: UInt64,
        timestampMs: UInt64,
        url: String,
        method: String,
        status: Int,
        mimeType: String,
        responseBody: String,
        retryAfterMs: UInt64? = nil
    ) {
        self.sequence = sequence
        self.timestampMs = timestampMs
        self.url = url
        self.method = method
        self.status = status
        self.mimeType = mimeType
        self.responseBody = responseBody
        self.retryAfterMs = retryAfterMs
    }
}

/// Offscreen-safe scroll request for virtualized timelines and tables (`vapor-browser scroll`).
public struct ScrollRequest: Codable, Equatable, Sendable {
    public let tabId: String
    public let direction: String
    public let pages: Double
    public let count: Int
    public let selector: String?
    public let countSelector: String?
    public let settleMs: Int

    public init(
        tabId: String,
        direction: String = "down",
        pages: Double = 1.0,
        count: Int = 1,
        selector: String? = nil,
        countSelector: String? = nil,
        settleMs: Int = 250
    ) {
        self.tabId = tabId
        self.direction = direction
        self.pages = pages
        self.count = count
        self.selector = selector
        self.countSelector = countSelector
        self.settleMs = settleMs
    }

    public func validated() throws -> ScrollRequest {
        guard !tabId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SiteCapabilityProblem("Provide a non-empty tabId to scroll.")
        }
        let dir = direction.lowercased()
        guard dir == "down" || dir == "up" else {
            throw SiteCapabilityProblem("Scroll direction must be 'down' or 'up'.")
        }
        guard pages.isFinite, (0.1...20.0).contains(pages) else {
            throw SiteCapabilityProblem("Scroll pages must be between 0.1 and 20.0.")
        }
        guard (1...50).contains(count) else {
            throw SiteCapabilityProblem("Scroll count must be between 1 and 50.")
        }
        guard (0...5_000).contains(settleMs) else {
            throw SiteCapabilityProblem("Scroll settleMs must be between 0 and 5000.")
        }
        return ScrollRequest(
            tabId: tabId,
            direction: dir,
            pages: pages,
            count: count,
            selector: selector?.isEmpty == true ? nil : selector,
            countSelector: countSelector?.isEmpty == true ? nil : countSelector,
            settleMs: settleMs
        )
    }
}

/// Structured scroll telemetry returned by `vapor-browser scroll`.
public struct ScrollResult: Codable, Equatable, Sendable {
    public let tabId: String
    public let stepsCompleted: Int
    public let scrollY: Double
    public let scrollHeight: Double
    public let innerHeight: Double
    public let atBottom: Bool
    public let mountedCount: Int?

    public init(
        tabId: String,
        stepsCompleted: Int,
        scrollY: Double,
        scrollHeight: Double,
        innerHeight: Double,
        atBottom: Bool,
        mountedCount: Int? = nil
    ) {
        self.tabId = tabId
        self.stepsCompleted = stepsCompleted
        self.scrollY = scrollY
        self.scrollHeight = scrollHeight
        self.innerHeight = innerHeight
        self.atBottom = atBottom
        self.mountedCount = mountedCount
    }
}

/// Terminal or intermediate durable receipt status for a capability invocation.
public enum CapabilityReceiptState: String, Codable, Equatable, Sendable {
    case running
    case ok
    case failed
    case confirmRequired = "confirm_required"
    case cancelled
    case handoffRequired = "handoff_required"
    case unknown
    case missing
}

/// Durable receipt persisted in SQLite WAL (`site_capability_receipts`) for idempotent replay and recovery.
public struct CapabilityReceipt: Codable, Equatable, Sendable {
    public let key: String
    public let capability: CapabilityId
    public let revisionDigest: String
    public let profile: String
    public let origin: String
    public let subject: String?
    public let handle: String?
    public let state: CapabilityReceiptState
    public let rungUsed: CapabilityRung?
    public let degradedFrom: [CapabilityRung]
    public let inspectedCount: Int
    public let output: JSONValue?
    public let planId: String?
    public let handoffId: String?
    public let reason: String?
    public let retryAfterMs: UInt64?
    public let attachments: [CapabilityAttachmentDigest]?

    public init(
        key: String,
        capability: CapabilityId,
        revisionDigest: String,
        profile: String,
        origin: String,
        subject: String? = nil,
        handle: String? = nil,
        state: CapabilityReceiptState,
        rungUsed: CapabilityRung? = nil,
        degradedFrom: [CapabilityRung] = [],
        inspectedCount: Int = 0,
        output: JSONValue? = nil,
        planId: String? = nil,
        handoffId: String? = nil,
        reason: String? = nil,
        retryAfterMs: UInt64? = nil,
        attachments: [CapabilityAttachmentDigest]? = nil
    ) {
        self.key = key
        self.capability = capability
        self.revisionDigest = revisionDigest
        self.profile = profile
        self.origin = origin
        self.subject = subject
        self.handle = handle
        self.state = state
        self.rungUsed = rungUsed
        self.degradedFrom = degradedFrom
        self.inspectedCount = inspectedCount
        self.output = output
        self.planId = planId
        self.handoffId = handoffId
        self.reason = reason
        self.retryAfterMs = retryAfterMs
        self.attachments = attachments
    }
}

/// Request payload for `vapor-browser op run` / `browser_op_run`.
public struct CapabilityRunRequest: Codable, Equatable, Sendable {
    public let key: String
    public let capability: CapabilityId
    public let profile: String
    public let tabId: String?
    public let expectedSubject: String?
    public let params: [String: JSONValue]
    public let maxRung: CapabilityRung?
    public let recover: Bool
    public let attachments: [CapabilityAttachment]

    public init(
        key: String,
        capability: CapabilityId,
        profile: String,
        tabId: String? = nil,
        expectedSubject: String? = nil,
        params: [String: JSONValue] = [:],
        maxRung: CapabilityRung? = nil,
        recover: Bool = false,
        attachments: [CapabilityAttachment] = []
    ) {
        self.key = key
        self.capability = capability
        self.profile = profile
        self.tabId = tabId
        self.expectedSubject = expectedSubject
        self.params = params
        self.maxRung = maxRung
        self.recover = recover
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey {
        case key, capability, profile, tabId, expectedSubject, params, maxRung, recover, attachments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.key = try c.decode(String.self, forKey: .key)
        self.capability = try c.decode(CapabilityId.self, forKey: .capability)
        self.profile = try c.decode(String.self, forKey: .profile)
        self.tabId = try c.decodeIfPresent(String.self, forKey: .tabId)
        self.expectedSubject = try c.decodeIfPresent(String.self, forKey: .expectedSubject)
        self.params = try c.decodeIfPresent([String: JSONValue].self, forKey: .params) ?? [:]
        self.maxRung = try c.decodeIfPresent(CapabilityRung.self, forKey: .maxRung)
        self.recover = try c.decodeIfPresent(Bool.self, forKey: .recover) ?? false
        self.attachments = try c.decodeIfPresent([CapabilityAttachment].self, forKey: .attachments) ?? []
    }
}

/// Request payload for `vapor-browser op prepare` / `browser_op_prepare` (two-phase write preparation).
public struct CapabilityPrepareRequest: Codable, Equatable, Sendable {
    public let key: String
    public let capability: CapabilityId
    public let profile: String
    public let tabId: String?
    public let expectedSubject: String?
    public let params: [String: JSONValue]
    public let attachments: [CapabilityAttachment]

    public init(
        key: String,
        capability: CapabilityId,
        profile: String,
        tabId: String? = nil,
        expectedSubject: String? = nil,
        params: [String: JSONValue] = [:],
        attachments: [CapabilityAttachment] = []
    ) {
        self.key = key
        self.capability = capability
        self.profile = profile
        self.tabId = tabId
        self.expectedSubject = expectedSubject
        self.params = params
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey {
        case key, capability, profile, tabId, expectedSubject, params, attachments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.key = try c.decode(String.self, forKey: .key)
        self.capability = try c.decode(CapabilityId.self, forKey: .capability)
        self.profile = try c.decode(String.self, forKey: .profile)
        self.tabId = try c.decodeIfPresent(String.self, forKey: .tabId)
        self.expectedSubject = try c.decodeIfPresent(String.self, forKey: .expectedSubject)
        self.params = try c.decodeIfPresent([String: JSONValue].self, forKey: .params) ?? [:]
        self.attachments = try c.decodeIfPresent([CapabilityAttachment].self, forKey: .attachments) ?? []
    }
}

/// Request payload for `vapor-browser op confirm` (CLI-only write confirmation or cancellation).
public struct CapabilityConfirmRequest: Codable, Equatable, Sendable {
    public let planId: String
    public let tabId: String?
    public let approve: Bool
    /// When true, opens the native window and asks the person via `WorkflowPrompt` before approving.
    public let promptInWindow: Bool
    /// Optional explicit readback reconciliation for an indeterminate (`unknown`) write fence.
    public let reconcileReadback: String?

    public init(
        planId: String,
        tabId: String? = nil,
        approve: Bool = true,
        promptInWindow: Bool = true,
        reconcileReadback: String? = nil
    ) {
        self.planId = planId
        self.tabId = tabId
        self.approve = approve
        self.promptInWindow = promptInWindow
        self.reconcileReadback = reconcileReadback
    }
}

/// Subject observation returned by `SiteCapabilityHostDriver.probeSubject`.
public struct ViewerSubjectSnapshot: Codable, Equatable, Sendable {
    public let origin: String
    public let url: String
    public let signedOut: Bool
    public let subject: String?
    public let handle: String?

    public init(origin: String, url: String, signedOut: Bool, subject: String? = nil, handle: String? = nil) {
        self.origin = origin
        self.url = url
        self.signedOut = signedOut
        self.subject = subject
        self.handle = handle
    }
}

/// In-tab `fetch()` descriptor constructed by `project.js` (`mode: "build_fetch"`).
public struct WarmFetchRequest: Codable, Equatable, Sendable {
    /// Optional API origin explicitly declared in `rung1.allowedApiOrigins`; nil targets the live page origin.
    public let origin: String?
    public let path: String
    public let method: String
    public let headers: [String: String]
    public let cookieMirrors: [Rung1CookieMirror]
    public let body: String?

    public init(
        origin: String? = nil,
        path: String,
        method: String = "GET",
        headers: [String: String] = [:],
        cookieMirrors: [Rung1CookieMirror] = [],
        body: String? = nil
    ) {
        self.origin = origin
        self.path = path
        self.method = method
        self.headers = headers
        self.cookieMirrors = cookieMirrors
        self.body = body
    }
}

/// Request payload for `vapor-browser op capture` / `vapor-browser teach --capture-network`.
public struct CapabilityCaptureRequest: Codable, Equatable, Sendable {
    public let tabId: String
    public let capability: CapabilityId
    public let scrollPages: Int
    public let waitMs: Int
    public let interactive: Bool
    public let message: String?

    public init(
        tabId: String,
        capability: CapabilityId,
        scrollPages: Int = 0,
        waitMs: Int = 1500,
        interactive: Bool = false,
        message: String? = nil
    ) {
        self.tabId = tabId
        self.capability = capability
        self.scrollPages = scrollPages
        self.waitMs = waitMs
        self.interactive = interactive
        self.message = message
    }
}

/// Structural DOM hints observed during network-capture teaching so the compiler can emit Rung 2 fallbacks.
public struct CapabilityCaptureDOMHint: Codable, Equatable, Sendable {
    public let hasTables: Bool
    public let tableHeaders: [String]
    public let articleCount: Int
    public let articleSelector: String?
    public let webpackGlobals: [String]

    public init(
        hasTables: Bool = false,
        tableHeaders: [String] = [],
        articleCount: Int = 0,
        articleSelector: String? = nil,
        webpackGlobals: [String] = []
    ) {
        self.hasTables = hasTables
        self.tableHeaders = tableHeaders
        self.articleCount = articleCount
        self.articleSelector = articleSelector
        self.webpackGlobals = webpackGlobals
    }
}

/// Secret-scrubbed network and DOM snapshot returned by the daemon for client-side package scaffolding.
public struct CapabilityCaptureSnapshot: Codable, Equatable, Sendable {
    public let status: String
    public let capability: CapabilityId
    public let profile: String
    public let origin: String
    public let path: String
    public let title: String
    public let allowedApiOrigins: [String]
    public let exchanges: [NetworkTapExchange]
    public let domHint: CapabilityCaptureDOMHint

    public init(
        status: String = "captured",
        capability: CapabilityId,
        profile: String,
        origin: String,
        path: String,
        title: String,
        allowedApiOrigins: [String] = [],
        exchanges: [NetworkTapExchange] = [],
        domHint: CapabilityCaptureDOMHint = CapabilityCaptureDOMHint()
    ) {
        self.status = status
        self.capability = capability
        self.profile = profile
        self.origin = origin
        self.path = path
        self.title = title
        self.allowedApiOrigins = allowedApiOrigins
        self.exchanges = exchanges
        self.domHint = domHint
    }
}

/// Response returned from an in-tab same-origin `fetch()` execution (Rung 1b).
public struct WarmFetchResponse: Codable, Equatable, Sendable {
    public let status: Int
    public let mimeType: String
    public let body: String
    public let retryAfterMs: UInt64?

    public init(status: Int, mimeType: String, body: String, retryAfterMs: UInt64? = nil) {
        self.status = status
        self.mimeType = mimeType
        self.body = body
        self.retryAfterMs = retryAfterMs
    }
}

/// The person's answer to a write review in the tab's window.
public enum WriteApprovalAnswer: Equatable, Sendable {
    /// The person chose the approval button.
    case approved
    /// The person saw the review and cancelled it, or closed or minimized the window.
    case declined
    /// The review never reached the screen, for example while the person was away. The reason says why.
    case notShown(String)
}

/// Browser host abstraction consumed by `SiteCapabilityStore` so the 4-rung state machine,
/// `ReadOnlyBailout`, `ViewerSubjectParity`, and `EngramLedger` write fencing run identically
/// against live `WKWebView` tabs and deterministic in-memory fault-injection drivers.
public protocol SiteCapabilityHostDriver: Sendable {
    /// Resolves an explicit tab or reuses/opens a tab in `profile` on `origin` (navigating to `entryPath` when needed).
    func acquireTab(
        profile: String,
        explicitTabId: String?,
        origin: String,
        entryPath: String?
    ) async throws -> (tabId: String, openedTemporary: Bool)

    /// Closes a temporary tab previously opened by `acquireTab`.
    func releaseTemporaryTab(tabId: String) async

    /// Applies `CapabilityManifest.ignoredRefusalPaths` to this operation's page traffic.
    func ignoreRefusals(pathPrefixes: [String]) async

    /// Probes current document origin, signed-out state, and active viewer subject/handle.
    func probeSubject(
        tabId: String,
        expectedOrigin: String,
        probe: SubjectProbeSpec?
    ) async throws -> ViewerSubjectSnapshot

    /// Attempts Rung 0 (`navigator.modelContext`) when the capability declares `rung0ToolName`.
    func tryWebMCP(
        tabId: String,
        toolName: String,
        params: [String: JSONValue]
    ) async throws -> JSONValue?

    /// Reads captured passive JSON responses from `allowedOrigins` matching `urlSubstrings`
    /// (and one of `bodySubstrings` when set), running optional `preSteps`, waiting up to `waitMs`,
    /// and scrolling `scrollPages` as configured.
    func readNetworkTap(
        tabId: String,
        allowedOrigins: Set<String>,
        urlSubstrings: [String],
        bodySubstrings: [String],
        scrollPages: Int,
        waitMs: Int,
        preSteps: [CapabilityUIStep],
        params: [String: JSONValue]
    ) async throws -> [NetworkTapExchange]

    /// Queries webpack chunks in the live page (or recent tap URLs) for a current GraphQL `queryId` for `operationName`.
    func discoverGraphQLQueryId(
        tabId: String,
        operationName: String,
        bundleGlobals: [String]
    ) async throws -> String?

    /// Executes an in-tab `fetch()` (Rung 1b) within `allowedOrigins` without copying cookies out of WebKit.
    func executeWarmFetch(
        tabId: String,
        expectedOrigin: String,
        allowedOrigins: Set<String>,
        request: WarmFetchRequest
    ) async throws -> WarmFetchResponse

    /// Executes Rung 2 UI steps (with optional verified media attachments) and optional isolated-world DOM extraction JavaScript.
    func executeUIMacro(
        tabId: String,
        origin: String,
        steps: [CapabilityUIStep],
        params: [String: JSONValue],
        attachments: [CapabilityAttachment],
        domExtractorJS: String?
    ) async throws -> JSONValue

    /// Presents the native window and asks the person via `WorkflowPrompt` to confirm a prepared write summary.
    /// Returns `.notShown` when the review never reached the screen, so the store can tell it from a decline.
    func promptWriteApproval(
        tabId: String,
        capability: CapabilityId,
        summary: String
    ) async throws -> WriteApprovalAnswer

    /// Evaluates isolated-world readback JavaScript in `tabId` after a write dispatch.
    func readbackWriteDom(
        tabId: String,
        script: String,
        params: [String: JSONValue]
    ) async throws -> JSONValue

    /// Starts a human handoff (`needsYou`) on `tabId` when signed out or gated by an interactive challenge.
    func requestHumanHandoff(
        tabId: String,
        message: String
    ) async throws -> String
}

public extension SiteCapabilityHostDriver {
    func ignoreRefusals(pathPrefixes: [String]) async {}
}
