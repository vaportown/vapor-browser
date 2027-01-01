// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Coordinates versioned site capability discovery, offline QuickJS fixture grading,
/// monotonic four-rung read execution, and two-phase `EngramLedger` confirmed writes.
public actor SiteCapabilityStore {
    public static let shared = SiteCapabilityStore()

    /// Write plan validity window in milliseconds (15 minutes).
    static let writePlanTTLMs: UInt64 = 15 * 60 * 1000

    /// What `op confirm` reports when the review window never reached the screen. Nothing was written.
    static func approvalNotShownMessage(planId: UUID, reason: String) -> String {
        let id = planId.uuidString
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return "approval_not_shown: The review for write plan '\(id)' did not reach the screen"
            + (why.isEmpty ? "" : " (\(why))")
            + ". Nothing was written and nothing was declined. The plan stays prepared until it expires."
            + " Run `vapor-browser op confirm \(id)` again when the person is at the Mac."
    }

    private static let redactedPlaceholder = "[REDACTED]"
    private static let sensitiveNormalizedKeys: Set<String> = [
        "authorization",
        "cookie",
        "setcookie",
        "token",
        "accesstoken",
        "refreshtoken",
        "authtoken",
        "sessiontoken",
        "sessionid",
        "idtoken",
        "csrftoken",
        "xcsrftoken",
        "xsrftoken",
        "oauthtoken",
        "apikey",
        "xapikey",
        "apisecret",
        "clientsecret",
        "privatekey",
        "password",
        "secret",
        "bearer",
    ]

    private let capabilitiesRootURL: URL
    private let stagedAttachmentsRootURL: URL
    private let historyStore: BrowserHistoryStore
    private let builtInPackagesById: [CapabilityId: CapabilityPackage]
    private let transformEvaluator: @Sendable (String, JSONValue) throws -> JSONValue
    private let clock: @Sendable () -> UInt64
    private let pacing: CapabilityPacing

    public init(
        capabilitiesRootURL: URL = SiteCapabilityStore.defaultCapabilitiesRootURL(),
        historyStore: BrowserHistoryStore = .shared,
        builtInPackages: [CapabilityPackage]? = nil
    ) {
        self.init(
            capabilitiesRootURL: capabilitiesRootURL,
            historyStore: historyStore,
            builtInPackages: builtInPackages,
            pacing: .standard
        )
    }

    init(
        capabilitiesRootURL: URL = SiteCapabilityStore.defaultCapabilitiesRootURL(),
        historyStore: BrowserHistoryStore = .shared,
        builtInPackages: [CapabilityPackage]? = nil,
        pacing: CapabilityPacing,
        transformEvaluator: @escaping @Sendable (String, JSONValue) throws -> JSONValue = { module, input in
            try EngramSandbox.transform(module: module, input: input, maxInputBytes: EngramSandbox.maxInputJSONBytes)
        },
        clock: @escaping @Sendable () -> UInt64 = { SiteCapabilityStore.currentTimeMs() }
    ) {
        self.pacing = pacing
        self.capabilitiesRootURL = capabilitiesRootURL
        self.stagedAttachmentsRootURL = capabilitiesRootURL
            .deletingLastPathComponent()
            .appendingPathComponent("staged-attachments", isDirectory: true)
        self.historyStore = historyStore
        let defaults = builtInPackages ?? BuiltInCapabilities.all
        var catalog: [CapabilityId: CapabilityPackage] = [:]
        for package in defaults {
            catalog[package.manifest.id] = package
        }
        self.builtInPackagesById = catalog
        self.transformEvaluator = transformEvaluator
        self.clock = clock
    }

    // MARK: - Nonisolated Utilities & Offline Grading

    public nonisolated static func defaultCapabilitiesRootURL() -> URL {
        let home: URL
        if let configuredHome = ProcessInfo.processInfo.environment["HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !configuredHome.isEmpty
        {
            home = URL(fileURLWithPath: configuredHome, isDirectory: true)
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser
        }
        return home
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("vapor-browser", isDirectory: true)
            .appendingPathComponent("capabilities", isDirectory: true)
    }

    public nonisolated static func currentTimeMs() -> UInt64 {
        let rawMs = Date().timeIntervalSince1970 * 1000.0
        guard rawMs.isFinite, rawMs > 0 else { return 0 }
        return UInt64(rawMs.rounded())
    }

    private static let sensitiveQueryParamKeys: Set<String> = [
        "token",
        "accesstoken",
        "refreshtoken",
        "authtoken",
        "idtoken",
        "sessiontoken",
        "csrftoken",
        "apikey",
        "key",
        "sig",
        "signature",
        "auth",
        "secret",
        "session",
        "sessionid",
        "ticket",
        "code",
        "password",
        "passwd",
        "cookie",
    ]

    public nonisolated static func scrubURL(_ raw: String) -> String {
        guard var components = URLComponents(string: raw) else {
            // Fail closed on unparseable URLs: drop fragment, redact query, and strip userinfo.
            var sanitized = raw
            if let hashIdx = sanitized.firstIndex(of: "#") {
                sanitized = String(sanitized[..<hashIdx])
            }
            if let queryIdx = sanitized.firstIndex(of: "?") {
                sanitized = String(sanitized[..<queryIdx]) + "?\(redactedPlaceholder)"
            }
            if let schemeRange = sanitized.range(of: "://") {
                let afterScheme = sanitized[schemeRange.upperBound...]
                let hostEnd = afterScheme.firstIndex(of: "/") ?? afterScheme.endIndex
                let authority = afterScheme[..<hostEnd]
                if let atIdx = authority.lastIndex(of: "@") {
                    let hostPart = afterScheme[sanitized.index(after: atIdx)...]
                    sanitized = String(sanitized[..<schemeRange.upperBound]) + String(hostPart)
                }
            }
            return sanitized
        }
        components.user = nil
        components.password = nil
        components.fragment = nil
        if let items = components.queryItems, !items.isEmpty {
            components.queryItems = items.map { item in
                let normalized = item.name
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                    .replacingOccurrences(of: "-", with: "")
                    .replacingOccurrences(of: "_", with: "")
                if sensitiveQueryParamKeys.contains(normalized) {
                    return URLQueryItem(name: item.name, value: redactedPlaceholder)
                }
                if let val = item.value, looksLikeSecretToken(val) {
                    return URLQueryItem(name: item.name, value: redactedPlaceholder)
                }
                return item
            }
        }
        return components.string ?? redactedPlaceholder
    }

    private nonisolated static func looksLikeSecretToken(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("bearer ") {
            return true
        }
        // Detect standard 3-segment JWTs (`eyJ... . eyJ... . ...`)
        if trimmed.hasPrefix("eyJ") {
            let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 3, parts[0].count >= 10, parts[1].count >= 10, parts[2].count >= 10 {
                let valid = parts.allSatisfy { segment in
                    segment.utf8.allSatisfy { byte in
                        (65...90).contains(byte) || (97...122).contains(byte)
                            || (48...57).contains(byte) || byte == 45 || byte == 95
                    }
                }
                if valid { return true }
            }
        }
        return false
    }

    public nonisolated static func scrubSecrets(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let fields):
            var scrubbed: [String: JSONValue] = [:]
            scrubbed.reserveCapacity(fields.count)
            for (key, child) in fields {
                let normalizedKey = key
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                    .replacingOccurrences(of: "-", with: "")
                    .replacingOccurrences(of: "_", with: "")
                if sensitiveNormalizedKeys.contains(normalizedKey) {
                    scrubbed[key] = .string(redactedPlaceholder)
                } else {
                    scrubbed[key] = scrubSecrets(child)
                }
            }
            return .object(scrubbed)
        case .array(let items):
            return .array(items.map(scrubSecrets))
        case .string(let text):
            if looksLikeSecretToken(text) {
                return .string(redactedPlaceholder)
            }
            let lowerTrimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lowerTrimmed.hasPrefix("http://") || lowerTrimmed.hasPrefix("https://") {
                return .string(scrubURL(text))
            }
            return value
        case .null, .bool, .int, .double:
            return value
        }
    }

    public nonisolated static func grade(package: CapabilityPackage) throws -> CapabilityGradeReport {
        try grade(packages: [package])[0]
    }

    /// Grades multiple capability packages concurrently, preserving package and fixture order.
    /// Each worker process evaluates up to `sandboxBatchSize` fixtures of one package, every
    /// fixture in a fresh QuickJS runtime, so fixtures of different packages never share a process.
    public nonisolated static func grade(packages: [CapabilityPackage]) throws -> [CapabilityGradeReport] {
        try grade(packages: packages, batchSize: sandboxBatchSize) { module, inputs in
            try EngramSandbox.transform(
                module: module,
                inputs: inputs,
                maxInputBytes: EngramSandbox.maxInputJSONBytes
            ).map { $0.mapError { $0 as Error } }
        }
    }

    /// Fixtures per worker process. Smaller batches spread one package across more cores;
    /// larger ones start fewer processes.
    static let sandboxBatchSize = 8

    nonisolated static func grade(
        package: CapabilityPackage,
        transformEvaluator: @escaping @Sendable (String, JSONValue) throws -> JSONValue
    ) throws -> CapabilityGradeReport {
        try grade(packages: [package], transformEvaluator: transformEvaluator)[0]
    }

    nonisolated static func grade(
        packages: [CapabilityPackage],
        transformEvaluator: @escaping @Sendable (String, JSONValue) throws -> JSONValue
    ) throws -> [CapabilityGradeReport] {
        try grade(packages: packages, batchSize: 1) { module, inputs in
            inputs.map { input in Result { try transformEvaluator(module, input) } }
        }
    }

    nonisolated static func grade(
        packages: [CapabilityPackage],
        batchSize: Int,
        batchEvaluator: @escaping @Sendable (String, [JSONValue]) throws -> [Result<JSONValue, Error>]
    ) throws -> [CapabilityGradeReport] {
        for package in packages {
            try package.manifest.validate()
        }

        let supportedModes: Set<String> = [
            "project_network",
            "project_dom",
            "build_fetch",
            "verify_preflight",
            "verify_readback",
        ]

        struct WorkItem: Sendable {
            let packageIndex: Int
            let fixtures: Range<Int>
        }

        let size = max(1, batchSize)
        let workItems: [WorkItem] = packages.enumerated().flatMap { pkgIdx, pkg in
            stride(from: 0, to: pkg.fixtures.count, by: size).map { start in
                WorkItem(packageIndex: pkgIdx, fixtures: start..<min(start + size, pkg.fixtures.count))
            }
        }

        final class LockedResults: @unchecked Sendable {
            private let lock = NSLock()
            private var results: [[CapabilityFixtureResult?]]
            private var fatalError: Error?

            init(counts: [Int]) {
                self.results = counts.map { Array(repeating: nil, count: $0) }
            }

            func store(_ result: CapabilityFixtureResult, pkg: Int, fix: Int) {
                lock.lock()
                results[pkg][fix] = result
                lock.unlock()
            }

            func recordFatal(_ error: Error) {
                lock.lock()
                if fatalError == nil { fatalError = error }
                lock.unlock()
            }

            func finish() throws -> [[CapabilityFixtureResult]] {
                lock.lock()
                defer { lock.unlock() }
                if let fatalError { throw fatalError }
                return results.map { $0.compactMap { $0 } }
            }
        }

        let collector = LockedResults(counts: packages.map { $0.fixtures.count })

        let evaluateItem: @Sendable (Int) -> Void = { itemIndex in
            let item = workItems[itemIndex]
            let package = packages[item.packageIndex]
            func store(_ fixtureIndex: Int, passed: Bool, detail: String?) {
                let fixture = package.fixtures[fixtureIndex]
                collector.store(
                    CapabilityFixtureResult(name: fixture.name, mode: fixture.mode, passed: passed, detail: detail),
                    pkg: item.packageIndex,
                    fix: fixtureIndex
                )
            }

            var evaluatedIndices: [Int] = []
            var envelopes: [JSONValue] = []
            for fixtureIndex in item.fixtures {
                let fixture = package.fixtures[fixtureIndex]
                guard supportedModes.contains(fixture.mode) else {
                    store(fixtureIndex, passed: false, detail: "Unsupported fixture mode '\(fixture.mode)'.")
                    continue
                }
                let mergedParams = mergedFixtureParameters(
                    manifest: package.manifest,
                    supplied: fixture.params
                )
                evaluatedIndices.append(fixtureIndex)
                envelopes.append(.object([
                    "mode": .string(fixture.mode),
                    "capability": .string(package.manifest.id.rawValue),
                    "params": .object(mergedParams),
                    "payload": fixture.rawPayload,
                ]))
            }
            guard !envelopes.isEmpty else { return }

            let outcomes: [Result<JSONValue, Error>]
            do {
                outcomes = try batchEvaluator(package.moduleSource, envelopes)
            } catch let sandboxError as EngramSandboxError where sandboxError == .unavailable {
                collector.recordFatal(sandboxError)
                return
            } catch {
                outcomes = Array(repeating: .failure(error), count: envelopes.count)
            }
            guard outcomes.count == envelopes.count else {
                collector.recordFatal(EngramSandboxError.unavailable)
                return
            }

            for (fixtureIndex, outcome) in zip(evaluatedIndices, outcomes) {
                let evaluated: JSONValue
                switch outcome {
                case .success(let value):
                    evaluated = value
                case .failure(let sandboxError as EngramSandboxError) where sandboxError == .unavailable:
                    collector.recordFatal(sandboxError)
                    return
                case .failure(let error):
                    store(fixtureIndex, passed: false, detail: error.localizedDescription)
                    continue
                }
                let fixture = package.fixtures[fixtureIndex]
                let check = verifyFixtureOutput(
                    mode: fixture.mode,
                    actual: evaluated,
                    expectedOutput: fixture.expectedOutput,
                    expectedInspectedCount: fixture.expectedInspectedCount
                )
                store(fixtureIndex, passed: check.passed, detail: check.detail)
            }
        }

        if workItems.count > 1 {
            DispatchQueue.concurrentPerform(iterations: workItems.count, execute: evaluateItem)
        } else if workItems.count == 1 {
            evaluateItem(0)
        }

        let perPackageResults = try collector.finish()
        return packages.enumerated().map { idx, package in
            let results = perPackageResults[idx]
            guard !package.fixtures.isEmpty else {
                return CapabilityGradeReport(
                    id: package.manifest.id,
                    revisionDigest: package.revisionDigest,
                    passed: false,
                    totalFixtures: 0,
                    passedFixtures: 0,
                    results: []
                )
            }
            let passedCount = results.filter(\.passed).count
            return CapabilityGradeReport(
                id: package.manifest.id,
                revisionDigest: package.revisionDigest,
                passed: passedCount == package.fixtures.count,
                totalFixtures: package.fixtures.count,
                passedFixtures: passedCount,
                results: results
            )
        }
    }

    // MARK: - Capability catalog and local repairs

    public func list(domain: String? = nil, archetype: String? = nil) throws -> [CapabilitySummary] {
        let normalizedFilter = domain?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        var merged = builtInPackagesById
        for userPackage in try loadAllUserPackages(domain: normalizedFilter) {
            merged[userPackage.manifest.id] = userPackage
        }
        let normalizedArchetype = archetype?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let filtered = merged.values.filter { package in
            if let filter = normalizedFilter, !filter.isEmpty, !Self.matchesDomain(package.manifest, filter: filter) {
                return false
            }
            if let archFilter = normalizedArchetype, !archFilter.isEmpty {
                guard let pkgArch = package.manifest.archetype?.lowercased() else {
                    return false
                }
                if pkgArch != archFilter && !pkgArch.hasPrefix(archFilter + ".") {
                    return false
                }
            }
            return true
        }

        return filtered
            .sorted { $0.manifest.id < $1.manifest.id }
            .map(\.summary)
    }

    // Cache only the checksum of bytes that passed this process's fixture checks.
    private var verifiedPackages: [CapabilityId: String] = [:]

    public func bundled(id: CapabilityId) throws -> CapabilityPackage {
        guard let package = builtInPackagesById[id] else {
            throw SiteCapabilityProblem("No bundled operation matches '\(id)'. Run vapor-browser op list.")
        }
        return package
    }

    public func inspect(id: CapabilityId) throws -> CapabilityPackage {
        if let local = try loadUserPackageIfPresent(id: id) { return local }
        return try bundled(id: id)
    }

    private func writableDirectory(_ id: CapabilityId) throws -> CapabilityDirectory {
        let root = try resolvedPackageDirectories(for: id).root
        guard let directory = try CapabilityDirectory(root: root, id: id, writing: true) else {
            throw CapabilityDirectory.invalid()
        }
        return directory
    }

    private func localState(_ directory: CapabilityDirectory) throws -> CapabilityRepair.LocalState {
        try CapabilityRepair.state(
            in: directory, bundled: builtInPackagesById[directory.id], verified: &verifiedPackages, using: transformEvaluator
        )
    }

    public func install(package: CapabilityPackage) throws -> CapabilitySummary {
        let id = package.manifest.id
        guard builtInPackagesById[id] == nil else {
            throw SiteCapabilityProblem("'\(id)' ships with Vapor Browser. Use op repair for a read or choose a personal ID.")
        }
        let candidate = try CapabilityRepair.candidate(package)
        try CapabilityRepair.grade(candidate, using: transformEvaluator)
        let directory = try writableDirectory(id)
        var previous: CapabilityPackage?
        if case .active(let active) = try localState(directory) { previous = active }
        verifiedPackages[id] = try directory.publish(.personal(package: candidate), previous: previous)
        return candidate.summary
    }

    public func repair(package: CapabilityPackage, base: String) throws -> CapabilitySummary {
        let id = package.manifest.id
        let shipped = try bundled(id: id)
        let candidate = try CapabilityRepair.candidate(package)
        let directory = try writableDirectory(id)
        let current = try localState(directory).package(id: id, bundled: shipped) ?? shipped
        guard current.revisionDigest == base else { throw Self.revisionChanged(id) }
        try CapabilityRepair.verify(candidate, replacing: current, using: transformEvaluator)
        let fingerprint = try CapabilityRepair.fingerprint(shipped)
        verifiedPackages[id] = try directory.publish(.repaired(package: candidate, bundled: fingerprint))
        return candidate.summary
    }

    public func restore(id: CapabilityId, base: String) throws -> CapabilitySummary {
        let shipped = try bundled(id: id)
        let directory = try writableDirectory(id)
        switch try localState(directory) {
        case .none:
            guard base == shipped.revisionDigest else { throw Self.revisionChanged(id) }
            return shipped.summary
        case .active(let active):
            guard base == active.revisionDigest else { throw Self.revisionChanged(id) }
        case .blocked(_, let recovery):
            guard base == recovery else { throw Self.revisionChanged(id) }
        }
        _ = try directory.publish(.restored(id: id))
        verifiedPackages.removeValue(forKey: id)
        return shipped.summary
    }

    private static func revisionChanged(_ id: CapabilityId) -> SiteCapabilityProblem {
        SiteCapabilityProblem("The revision of '\(id)' changed. Run vapor-browser op inspect \(id) before trying again.")
    }

    // MARK: - 4-Rung Read Execution & Write Delegation

    public func run(
        request: CapabilityRunRequest,
        driver: any SiteCapabilityHostDriver,
        nowMs: UInt64 = SiteCapabilityStore.currentTimeMs()
    ) async throws -> CapabilityReceipt {
        try Self.validateReceiptKey(request.key)
        let package = try inspect(id: request.capability)
        let manifest = package.manifest
        let normalizedProfile = try Self.validateProfile(request.profile)
        let resolvedParams = try Self.resolveParameters(manifest: manifest, supplied: request.params)
        guard let primaryOrigin = manifest.allowedOrigins.first else {
            throw SiteCapabilityProblem("Capability '\(manifest.id)' defines no allowed origins.")
        }
        let validatedAttachments = try CapabilityAttachment.validateBatch(request.attachments)
        let attachmentDigests = validatedAttachments.map(\.digest)
        // Recovery verifies the original request even after a projector repair changed its revision.
        let stored = request.recover ? try await historyStore.capabilityRecoveryRecord(key: request.key) : nil
        let revision = stored?.receipt.revisionDigest ?? package.revisionDigest
        let signature = try Self.requestSignature(
            capability: manifest.id,
            revisionDigest: revision,
            profile: normalizedProfile,
            params: resolvedParams,
            expectedSubject: request.expectedSubject,
            attachments: attachmentDigests
        )

        if manifest.safety == .read && !validatedAttachments.isEmpty {
            throw SiteCapabilityProblem(
                "Capability '\(manifest.id)' is read-only and does not accept file attachments."
            )
        }

        // Before 0.13 a request with --subject had the same digest as one
        // without it. Only return a saved result whose observed viewer matches.
        // Never rebind a key, change a write plan, or start work on this path.
        if let stored, stored.signature != signature {
            let receipt = stored.receipt
            guard let expected = request.expectedSubject,
                  receipt.key == request.key, receipt.capability == manifest.id, receipt.profile == normalizedProfile,
                  receipt.state != .running, receipt.state != .handoffRequired,
                  receipt.reason != "origin_mismatch", receipt.reason != "subject_mismatch",
                  Self.matchesExpectedSubject(expected: expected, subject: receipt.subject, handle: receipt.handle),
                  stored.signature == (try Self.requestSignature(
                    capability: manifest.id, revisionDigest: revision, profile: normalizedProfile,
                    params: resolvedParams, attachments: attachmentDigests
                  ))
            else { throw SiteCapabilityProblem("Receipt key is already bound to a different capability request.") }
            return receipt
        }

        if manifest.safety == .writeConfirmed && !request.recover {
            return try await prepare(
                request: CapabilityPrepareRequest(
                    key: request.key,
                    capability: request.capability,
                    profile: normalizedProfile,
                    tabId: request.tabId,
                    expectedSubject: request.expectedSubject,
                    params: resolvedParams,
                    attachments: validatedAttachments
                ),
                driver: driver,
                nowMs: nowMs
            )
        }

        let prior = request.recover
            ? stored?.receipt
            : try await historyStore.lookupCapabilityReceipt(key: request.key, signature: signature)
        if let prior {
            if manifest.safety == .writeConfirmed || !request.recover || prior.state != .running { return prior }
        } else if request.recover {
            return CapabilityReceipt(
                key: request.key, capability: manifest.id, revisionDigest: revision,
                profile: normalizedProfile, origin: primaryOrigin, state: .missing
            )
        }

        // A package upgrade can change its origin. Recovery takes the original
        // reader's lock and never evaluates a new path or opens a tab.
        let entryPath = request.recover ? nil : try Self.resolveEntryPath(manifest: manifest, params: resolvedParams)
        let permit = try await admit(
            profile: normalizedProfile, origin: prior?.origin ?? primaryOrigin, package: package,
            phase: request.recover ? .recover : .read, revision: revision
        )
        // Another process can own the same receipt. Only its owner may turn a running
        // read into an interruption after the operating system releases the lock.
        defer { withExtendedLifetime(permit) {} }
        if let prior = try await historyStore.claimCapabilityRead(
            key: request.key, signature: signature, capability: manifest.id,
            revisionDigest: revision, profile: normalizedProfile, origin: primaryOrigin,
            recover: request.recover, nowMs: nowMs
        ) { return prior }

        await driver.ignoreRefusals(pathPrefixes: manifest.ignoredRefusalPaths)
        // Settle the receipt before releasing the permit. A simultaneous recovery
        // must never replace an observed failure with an interruption.
        do {
            return try await withAcquiredTab(
                permit: permit,
                driver: driver,
                profile: normalizedProfile,
                explicitTabId: request.tabId,
                origin: primaryOrigin,
                entryPath: entryPath,
                onFailure: { error in
                    if error is CapabilityDeferral {
                        try await self.historyStore.releaseUnstartedRead(key: request.key, signature: signature)
                        return nil
                    }
                    if error is CancellationError { return nil }
                    let stop = error as? CapabilityHTTPStop
                    let reason = error is PendingSiteRequest ? "pending_site_request" : "driver_error"
                    let failed = CapabilityReceipt(
                        key: request.key, capability: manifest.id, revisionDigest: package.revisionDigest,
                        profile: normalizedProfile, origin: primaryOrigin, state: .failed,
                        reason: stop?.reason ?? reason, retryAfterMs: stop?.retryAfterMs
                    )
                    return try await self.historyStore.finishCapabilityRead(
                        failed, signature: signature, permit: permit, nowMs: self.clock()
                    )
                }
            ) { tabId in
                let snapshot = try await settledSubject(
                    driver: driver,
                    tabId: tabId,
                    expectedOrigin: primaryOrigin,
                    allowedOrigins: manifest.allowedOrigins,
                    probe: manifest.subjectProbe
                )
                let observedOrigin = Self.normalizedOriginOrRaw(snapshot.origin)
                let isAllowedOrigin = manifest.allowedOrigins.contains(observedOrigin)
                let isDeclaredSignedOutOrigin = manifest.subjectProbe?.signedOutOrigins.contains(observedOrigin) == true
                if (isAllowedOrigin || isDeclaredSignedOutOrigin) && (snapshot.signedOut || isDeclaredSignedOutOrigin) {
                    try await historyStore.reserveStop(permit, outcome: .signIn, retryAfterMs: nil, nowMs: clock())
                    let message = "Sign in to \(primaryOrigin) in profile '\(normalizedProfile)', then choose Return to agent."
                    let handoffId = try await driver.requestHumanHandoff(
                        tabId: tabId,
                        message: message
                    )
                    let handoffReceipt = CapabilityReceipt(
                        key: request.key,
                        capability: manifest.id,
                        revisionDigest: package.revisionDigest,
                        profile: normalizedProfile,
                        origin: observedOrigin,
                        subject: snapshot.subject,
                        handle: snapshot.handle,
                        state: .handoffRequired,
                        rungUsed: .handoff,
                        handoffId: handoffId,
                        reason: "signed_out"
                    )
                    return try await historyStore.finishCapabilityRead(
                        handoffReceipt, signature: signature, permit: permit, nowMs: clock()
                    )
                }

                guard isAllowedOrigin else {
                    let mismatch = CapabilityReceipt(
                        key: request.key,
                        capability: manifest.id,
                        revisionDigest: package.revisionDigest,
                        profile: normalizedProfile,
                        origin: observedOrigin,
                        subject: snapshot.subject,
                        handle: snapshot.handle,
                        state: .failed,
                        reason: "origin_mismatch"
                    )
                    return try await historyStore.finishCapabilityRead(
                        mismatch, signature: signature, permit: permit, nowMs: clock()
                    )
                }

                if let expected = request.expectedSubject,
                   !expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !Self.matchesExpectedSubject(expected: expected, subject: snapshot.subject, handle: snapshot.handle)
                {
                    let subjectMismatch = CapabilityReceipt(
                        key: request.key,
                        capability: manifest.id,
                        revisionDigest: package.revisionDigest,
                        profile: normalizedProfile,
                        origin: observedOrigin,
                        subject: snapshot.subject,
                        handle: snapshot.handle,
                        state: .failed,
                        reason: "subject_mismatch"
                    )
                    return try await historyStore.finishCapabilityRead(
                        subjectMismatch, signature: signature, permit: permit, nowMs: clock()
                    )
                }

                try await historyStore.bindViewer(permit, viewer: snapshot, nowMs: clock())
                let ceiling = request.maxRung ?? .handoff
                var degradedFrom: [CapabilityRung] = []

                // Rung 0: WebMCP (`navigator.modelContext`)
                if CapabilityRung.webMCP.rank <= ceiling.rank,
                   let toolName = manifest.rung0ToolName,
                   !toolName.isEmpty
                {
                    var webMcpOutput: JSONValue?
                    do {
                        webMcpOutput = try await driver.tryWebMCP(
                            tabId: tabId,
                            toolName: toolName,
                            params: resolvedParams
                        )
                    } catch let stop as CapabilityHTTPStop {
                        throw stop
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        webMcpOutput = nil
                    }

                    if let rawOutput = webMcpOutput {
                        if let stop = CapabilityHTTPStop.applicationError(in: rawOutput) { throw stop }
                        let scrubbed = Self.scrubSecrets(rawOutput)
                        let receipt = CapabilityReceipt(
                            key: request.key,
                            capability: manifest.id,
                            revisionDigest: package.revisionDigest,
                            profile: normalizedProfile,
                            origin: observedOrigin,
                            subject: snapshot.subject,
                            handle: snapshot.handle,
                            state: .ok,
                            rungUsed: .webMCP,
                            degradedFrom: degradedFrom,
                            inspectedCount: Self.inferredInspectedCount(from: scrubbed),
                            output: scrubbed
                        )
                        return try await historyStore.finishCapabilityRead(
                            receipt, signature: signature, permit: permit, nowMs: clock()
                        )
                    }
                    degradedFrom.append(.webMCP)
                }

                // Rung 1a: Passive `NetworkTap` JSON projection
                // A signed-in page can answer from a host the tap does not read.
                if CapabilityRung.networkTap.rank <= ceiling.rank,
                   let rung1 = manifest.rung1,
                   !rung1.tapUrlSubstrings.isEmpty,
                   !(rung1.tapSignedOutOnly && (snapshot.handle != nil || snapshot.subject != nil))
                {
                    let allowedRung1Origins = Self.allowedRung1Origins(
                        observedOrigin: observedOrigin,
                        rung1: rung1
                    )
                    let scrollPages = Self.resolvedTapScrollPages(rung1: rung1, params: resolvedParams)
                    var tapProjection: (inspectedCount: Int, output: JSONValue)?
                    do {
                        let exchanges = try await driver.readNetworkTap(
                            tabId: tabId,
                            allowedOrigins: allowedRung1Origins,
                            urlSubstrings: rung1.tapUrlSubstrings,
                            bodySubstrings: rung1.tapBodySubstrings,
                            scrollPages: scrollPages,
                            waitMs: rung1.tapWaitMs,
                            preSteps: rung1.tapPreSteps,
                            params: resolvedParams
                        )
                        let eligibleExchanges = exchanges.filter { exchange in
                            guard let exURL = URL(string: exchange.url),
                                  let exOrigin = try? LearnedWorkflow.origin(of: exURL),
                                  allowedRung1Origins.contains(exOrigin)
                            else {
                                return false
                            }
                            return true
                        }
                        if let stop = CapabilityHTTPStop.strongest(eligibleExchanges) { throw stop }
                        // Bound cumulative network payload bytes to fit inside EngramSandbox.maxInputJSONBytes
                        // while preserving chronological order and favoring the newest captured exchanges.
                        let maxBatchBytes = NetworkTapExchange.maxBatchBytes
                        var selectedReversed: [NetworkTapExchange] = []
                        var runningBytes = 0
                        for exchange in eligibleExchanges.reversed() {
                            guard (200..<300).contains(exchange.status) else { break }
                            let bodyBytes = exchange.responseBody.utf8.count
                            if !selectedReversed.isEmpty && runningBytes + bodyBytes > maxBatchBytes {
                                break
                            }
                            if bodyBytes <= maxBatchBytes {
                                selectedReversed.append(exchange)
                                runningBytes += bodyBytes
                            }
                        }
                        let parsedBodies: [JSONValue] = try selectedReversed.reversed().compactMap { exchange in
                            guard let data = exchange.responseBody.data(using: .utf8),
                                  let json = try? JSONDecoder().decode(JSONValue.self, from: data)
                            else {
                                return nil
                            }
                            if let stop = CapabilityHTTPStop.applicationError(in: json, retryAfterMs: exchange.retryAfterMs) {
                                throw stop
                            }
                            return .object([
                                "url": .string(exchange.url),
                                "method": .string(exchange.method),
                                "status": .int(Int64(exchange.status)),
                                "body": json,
                            ])
                        }
                        if !parsedBodies.isEmpty {
                            tapProjection = try await project(
                                package: package, params: resolvedParams, payload: .array(parsedBodies),
                                rung: .networkTap, permit: permit
                            )
                        }
                    } catch let stop as CapabilityHTTPStop {
                        throw stop
                    } catch let pending as PendingSiteRequest {
                        throw pending
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        tapProjection = nil
                    }

                    if let projection = tapProjection {
                        let scrubbed = Self.scrubSecrets(projection.output)
                        let receipt = CapabilityReceipt(
                            key: request.key,
                            capability: manifest.id,
                            revisionDigest: package.revisionDigest,
                            profile: normalizedProfile,
                            origin: observedOrigin,
                            subject: snapshot.subject,
                            handle: snapshot.handle,
                            state: .ok,
                            rungUsed: .networkTap,
                            degradedFrom: degradedFrom,
                            inspectedCount: projection.inspectedCount,
                            output: scrubbed
                        )
                        return try await historyStore.finishCapabilityRead(
                            receipt, signature: signature, permit: permit, nowMs: clock()
                        )
                    }
                    degradedFrom.append(.networkTap)
                }

                // Rung 1b: Active in-tab `warmFetch` (same-origin or manifest-allowlisted API origin)
                if CapabilityRung.warmFetch.rank <= ceiling.rank,
                   let rung1 = manifest.rung1,
                   rung1.warmFetchEnabled
                {
                    let allowedRung1Origins = Self.allowedRung1Origins(
                        observedOrigin: observedOrigin,
                        rung1: rung1
                    )
                    var warmProjection: (inspectedCount: Int, output: JSONValue)?
                    do {
                        let queryId = try await resolveGraphQLQueryId(
                            rung1: rung1,
                            tabId: tabId,
                            driver: driver
                        )
                        let buildPayload: JSONValue = .object([
                            "origin": .string(observedOrigin),
                            "allowedApiOrigins": .array(rung1.allowedApiOrigins.map(JSONValue.string)),
                            "queryId": queryId.map(JSONValue.string) ?? .null,
                            "operationName": rung1.graphqlOperationName.map(JSONValue.string) ?? .null,
                            "subject": snapshot.subject.map(JSONValue.string) ?? .null,
                            "handle": snapshot.handle.map(JSONValue.string) ?? .null,
                        ])
                        // A repaired projector may interpret a response. The bundled package
                        // alone chooses the method, path, and headers sent to a bundled site.
                        let built = try evaluateTransform(
                            package: builtInPackagesById[manifest.id] ?? package,
                            mode: "build_fetch",
                            params: resolvedParams,
                            payload: buildPayload
                        )
                        if let warmRequest = Self.parseWarmFetchDescriptor(
                            built,
                            defaultCookieMirrors: rung1.cookieMirrors,
                            allowedOrigins: allowedRung1Origins
                        ) {
                            // A passive tap may observe a POST. Generating one needs a write plan.
                            guard ["GET", "HEAD"].contains(warmRequest.method) else {
                                let blocked = CapabilityReceipt(
                                    key: request.key, capability: manifest.id, revisionDigest: package.revisionDigest,
                                    profile: normalizedProfile, origin: observedOrigin,
                                    state: .failed, degradedFrom: degradedFrom, reason: "unsafe_read_method"
                                )
                                return try await historyStore.finishCapabilityRead(
                                    blocked, signature: signature, permit: permit, nowMs: clock()
                                )
                            }
                            let response = try await driver.executeWarmFetch(
                                tabId: tabId,
                                expectedOrigin: observedOrigin,
                                allowedOrigins: allowedRung1Origins,
                                request: warmRequest
                            )
                            if let stop = CapabilityHTTPStop(status: response.status, retryAfterMs: response.retryAfterMs) {
                                throw stop
                            }
                            if (200..<300).contains(response.status),
                               let bodyData = response.body.data(using: .utf8),
                               let bodyJSON = try? JSONDecoder().decode(JSONValue.self, from: bodyData)
                            {
                                if let stop = CapabilityHTTPStop.applicationError(in: bodyJSON, retryAfterMs: response.retryAfterMs) { throw stop }
                                let targetOrigin = warmRequest.origin ?? observedOrigin
                                let exchange: JSONValue = .object([
                                    "url": .string(targetOrigin + warmRequest.path),
                                    "method": .string(warmRequest.method),
                                    "status": .int(Int64(response.status)),
                                    "body": bodyJSON,
                                ])
                                warmProjection = try await project(
                                    package: package, params: resolvedParams, payload: .array([exchange]),
                                    rung: .warmFetch, permit: permit
                                )
                            }
                        }
                    } catch let stop as CapabilityHTTPStop {
                        throw stop
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        warmProjection = nil
                    }

                    if let projection = warmProjection {
                        let scrubbed = Self.scrubSecrets(projection.output)
                        let receipt = CapabilityReceipt(
                            key: request.key,
                            capability: manifest.id,
                            revisionDigest: package.revisionDigest,
                            profile: normalizedProfile,
                            origin: observedOrigin,
                            subject: snapshot.subject,
                            handle: snapshot.handle,
                            state: .ok,
                            rungUsed: .warmFetch,
                            degradedFrom: degradedFrom,
                            inspectedCount: projection.inspectedCount,
                            output: scrubbed
                        )
                        return try await historyStore.finishCapabilityRead(
                            receipt, signature: signature, permit: permit, nowMs: clock()
                        )
                    }
                    degradedFrom.append(.warmFetch)
                }

                // Rung 2: Bounded semantic UI macro + isolated-world DOM extraction
                let hasRung2 = !manifest.rung2Steps.isEmpty
                    || (manifest.rung2DomExtractorJS?.isEmpty == false)
                if CapabilityRung.uiMacro.rank <= ceiling.rank, hasRung2 {
                    var domProjection: (inspectedCount: Int, output: JSONValue)?
                    do {
                        let rawSlice = try await driver.executeUIMacro(
                            tabId: tabId,
                            origin: observedOrigin,
                            steps: manifest.rung2Steps,
                            params: resolvedParams,
                            attachments: [],
                            domExtractorJS: manifest.rung2DomExtractorJS
                        )
                        // A list can finish loading for a different account. Bind
                        // identity from the same DOM sample before projecting it.
                        if let observed = rawSlice["observedViewerHandle"] {
                            let handle = Self.normalizeHandle(observed.stringValue ?? "")
                            if handle.isEmpty || handle != Self.normalizeHandle(snapshot.handle ?? "") {
                                let receipt = CapabilityReceipt(
                                    key: request.key, capability: manifest.id, revisionDigest: package.revisionDigest,
                                    profile: normalizedProfile, origin: observedOrigin, subject: snapshot.subject,
                                    handle: snapshot.handle, state: .failed, reason: "subject_mismatch"
                                )
                                return try await historyStore.finishCapabilityRead(
                                    receipt, signature: signature, permit: permit, nowMs: clock()
                                )
                            }
                        }
                        domProjection = try await project(
                            package: package, params: resolvedParams, payload: rawSlice,
                            rung: .uiMacro, permit: permit
                        )
                    } catch let stop as CapabilityHTTPStop {
                        throw stop
                    } catch let pending as PendingSiteRequest {
                        throw pending
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        domProjection = nil
                    }

                    if let projection = domProjection {
                        let scrubbed = Self.scrubSecrets(projection.output)
                        let receipt = CapabilityReceipt(
                            key: request.key,
                            capability: manifest.id,
                            revisionDigest: package.revisionDigest,
                            profile: normalizedProfile,
                            origin: observedOrigin,
                            subject: snapshot.subject,
                            handle: snapshot.handle,
                            state: .ok,
                            rungUsed: .uiMacro,
                            degradedFrom: degradedFrom,
                            inspectedCount: projection.inspectedCount,
                            output: scrubbed
                        )
                        return try await historyStore.finishCapabilityRead(
                            receipt, signature: signature, permit: permit, nowMs: clock()
                        )
                    }
                    degradedFrom.append(.uiMacro)
                }

                let reason = degradedFrom.isEmpty
                    ? "no_eligible_rung_within_ceiling"
                    : "all_eligible_rungs_failed"
                let failedReceipt = CapabilityReceipt(
                    key: request.key,
                    capability: manifest.id,
                    revisionDigest: package.revisionDigest,
                    profile: normalizedProfile,
                    origin: observedOrigin,
                    subject: snapshot.subject,
                    handle: snapshot.handle,
                    state: .failed,
                    degradedFrom: degradedFrom,
                    reason: reason
                )
                return try await historyStore.finishCapabilityRead(
                    failedReceipt, signature: signature, permit: permit, nowMs: clock()
                )
            }
        }
    }

    // MARK: - Two-Phase `writeConfirmed` Execution (`prepare` & `confirm`)

    public func prepare(
        request: CapabilityPrepareRequest,
        driver: any SiteCapabilityHostDriver,
        nowMs: UInt64 = SiteCapabilityStore.currentTimeMs()
    ) async throws -> CapabilityReceipt {
        try Self.validateReceiptKey(request.key)
        let package = try inspect(id: request.capability)
        let manifest = package.manifest
        guard manifest.safety == .writeConfirmed else {
            throw SiteCapabilityProblem(
                "Capability '\(manifest.id)' is read-only; run it directly instead of preparing a write."
            )
        }

        let normalizedProfile = try Self.validateProfile(request.profile)
        let resolvedParams = try Self.resolveParameters(manifest: manifest, supplied: request.params)
        let validatedAttachments = try CapabilityAttachment.validateBatch(request.attachments)
        if !validatedAttachments.isEmpty && !manifest.allowsAttachments {
            throw SiteCapabilityProblem(
                "Capability '\(manifest.id)' does not support media attachments."
            )
        }
        let attachmentDigests = validatedAttachments.map(\.digest)
        guard let primaryOrigin = manifest.allowedOrigins.first else {
            throw SiteCapabilityProblem("Capability '\(manifest.id)' defines no allowed origins.")
        }
        let signature = try Self.requestSignature(
            capability: manifest.id,
            revisionDigest: package.revisionDigest,
            profile: normalizedProfile,
            params: resolvedParams,
            expectedSubject: request.expectedSubject,
            attachments: attachmentDigests
        )

        if let existing = try await historyStore.lookupCapabilityReceipt(
            key: request.key,
            signature: signature
        ) {
            return existing
        }

        let entryPath = try Self.resolveEntryPath(
            manifest: manifest,
            params: resolvedParams
        )

        let permit = try await admit(
            profile: normalizedProfile, origin: primaryOrigin, package: package, phase: .prepare
        )
        if let existing = try await historyStore.lookupCapabilityReceipt(key: request.key, signature: signature) {
            return existing
        }
        return try await withAcquiredTab(
            permit: permit,
            driver: driver,
            profile: normalizedProfile,
            explicitTabId: request.tabId,
            origin: primaryOrigin,
            entryPath: entryPath
        ) { tabId in
            let snapshot = try await settledSubject(
                driver: driver,
                tabId: tabId,
                expectedOrigin: primaryOrigin,
                allowedOrigins: manifest.allowedOrigins,
                probe: manifest.subjectProbe
            )
            let observedOrigin = Self.normalizedOriginOrRaw(snapshot.origin)
            let isAllowedOrigin = manifest.allowedOrigins.contains(observedOrigin)
            let isDeclaredSignedOutOrigin = manifest.subjectProbe?.signedOutOrigins.contains(observedOrigin) == true
            if (isAllowedOrigin || isDeclaredSignedOutOrigin) && (snapshot.signedOut || isDeclaredSignedOutOrigin) {
                try await historyStore.reserveStop(permit, outcome: .signIn, retryAfterMs: nil, nowMs: clock())
                let message = "Sign in to \(primaryOrigin) in profile '\(normalizedProfile)', then choose Return to agent."
                let handoffId = try await driver.requestHumanHandoff(
                    tabId: tabId,
                    message: message
                )
                let receipt = CapabilityReceipt(
                    key: request.key,
                    capability: manifest.id,
                    revisionDigest: package.revisionDigest,
                    profile: normalizedProfile,
                    origin: observedOrigin,
                    subject: snapshot.subject,
                    handle: snapshot.handle,
                    state: .handoffRequired,
                    rungUsed: .handoff,
                    handoffId: handoffId,
                    reason: "signed_out"
                )
                return try await historyStore.saveStandaloneCapabilityReceipt(
                    receipt,
                    signature: signature,
                    nowMs: nowMs
                )
            }

            guard isAllowedOrigin else {
                let receipt = CapabilityReceipt(
                    key: request.key,
                    capability: manifest.id,
                    revisionDigest: package.revisionDigest,
                    profile: normalizedProfile,
                    origin: observedOrigin,
                    subject: snapshot.subject,
                    handle: snapshot.handle,
                    state: .failed,
                    reason: "origin_mismatch"
                )
                return try await historyStore.saveStandaloneCapabilityReceipt(
                    receipt,
                    signature: signature,
                    nowMs: nowMs
                )
            }

            if let expected = request.expectedSubject,
               !expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !Self.matchesExpectedSubject(expected: expected, subject: snapshot.subject, handle: snapshot.handle)
            {
                let receipt = CapabilityReceipt(
                    key: request.key,
                    capability: manifest.id,
                    revisionDigest: package.revisionDigest,
                    profile: normalizedProfile,
                    origin: observedOrigin,
                    subject: snapshot.subject,
                    handle: snapshot.handle,
                    state: .failed,
                    reason: "subject_mismatch"
                )
                return try await historyStore.saveStandaloneCapabilityReceipt(
                    receipt,
                    signature: signature,
                    nowMs: nowMs
                )
            }

            try await historyStore.bindViewer(permit, viewer: snapshot, nowMs: clock())
            guard let resolvedSubject = Self.resolveWriteSubject(from: snapshot) else {
                throw SiteCapabilityProblem("Write capabilities require an observable signed-in subject.")
            }

            let preflightOutcome = try await runWritePreflight(
                package: package,
                tabId: tabId,
                observedOrigin: observedOrigin,
                snapshot: snapshot,
                params: resolvedParams,
                attachmentDigests: attachmentDigests,
                driver: driver
            )

            let createdMs = Self.clampedCreatedMs(nowMs)
            let expiresAt = UInt64(createdMs) + Self.writePlanTTLMs
            let scope: EngramWriteScope
            do {
                scope = try EngramWriteScope(
                    profile: normalizedProfile,
                    origin: observedOrigin,
                    subject: resolvedSubject,
                    capability: manifest.id.rawValue,
                    revision: package.revisionDigest
                )
            } catch {
                throw SiteCapabilityProblem("Invalid write scope for capability '\(manifest.id)'.")
            }

            let plan = EngramWritePlan(
                scope: scope,
                requestDigest: signature,
                expiresAt: expiresAt
            )
            let summary = Self.formatWriteSummary(
                manifest: manifest,
                profile: normalizedProfile,
                origin: observedOrigin,
                subjectDisplay: snapshot.handle ?? resolvedSubject,
                params: resolvedParams,
                attachments: attachmentDigests,
                preflightDetail: preflightOutcome.summaryDetail
            )
            let preparedReceipt = CapabilityReceipt(
                key: request.key,
                capability: manifest.id,
                revisionDigest: package.revisionDigest,
                profile: normalizedProfile,
                origin: observedOrigin,
                subject: snapshot.subject ?? resolvedSubject,
                handle: snapshot.handle,
                state: .confirmRequired,
                planId: plan.id.uuidString,
                attachments: attachmentDigests.isEmpty ? nil : attachmentDigests
            )

            pruneExpiredStagedAttachments(nowMs: nowMs)
            if !validatedAttachments.isEmpty {
                try saveStagedAttachments(validatedAttachments, for: plan.id)
            }

            do {
                let committed = try await historyStore.prepareCapabilityWrite(
                    plan: plan,
                    receipt: preparedReceipt,
                    signature: signature,
                    params: resolvedParams,
                    attachmentDigests: attachmentDigests,
                    preflightOutcome: preflightOutcome,
                    summary: summary,
                    createdMs: createdMs,
                    nowMs: nowMs
                )
                if committed.planId != plan.id.uuidString {
                    deleteStagedAttachments(for: plan.id)
                }
                return committed
            } catch {
                deleteStagedAttachments(for: plan.id)
                throw error
            }
        }
    }

    public func confirm(
        request: CapabilityConfirmRequest,
        driver: any SiteCapabilityHostDriver,
        nowMs: UInt64? = nil
    ) async throws -> CapabilityReceipt {
        let initialNowMs = nowMs ?? clock()
        let trimmedPlanId = request.planId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let planUUID = UUID(uuidString: trimmedPlanId) else {
            throw SiteCapabilityProblem("Invalid write plan identifier '\(request.planId)'.")
        }

        // Cancellation stays local, even if the package changed or the site asked us to wait.
        if !request.approve, request.reconcileReadback == nil {
            let cancelled = try await historyStore.cancelCapabilityWrite(
                planId: planUUID,
                reason: "cancelled",
                nowMs: initialNowMs
            )
            deleteStagedAttachments(for: planUUID)
            return cancelled
        }

        let stored = try await historyStore.loadCapabilityWrite(
            planId: planUUID, forDispatch: request.reconcileReadback == nil
        )
        let package = try inspect(id: stored.capabilityId)
        let manifest = package.manifest
        let original = stored.plan.scope
        guard manifest.safety == .writeConfirmed, manifest.id.rawValue == original.capability,
              manifest.allowedOrigins.contains(original.origin) else {
            throw SiteCapabilityProblem("This write plan needs an operation that covers the original site.")
        }
        let sameRevision = package.revisionDigest == original.revision
        guard request.reconcileReadback != nil || sameRevision else {
            throw SiteCapabilityProblem("The operation changed. Cancel this plan and prepare a new one.")
        }
        // A new version may verify the viewer to record evidence for an old write.
        // Never interpolate the old inputs into a different version's URL.
        let entryPath = sameRevision ? try Self.resolveEntryPath(manifest: manifest, params: stored.params) : nil

        // Explicit readback reconciliation of an indeterminate write fence.
        if let rawReconcile = request.reconcileReadback {
            guard stored.ledgerPhase.needsReadback else {
                throw SiteCapabilityProblem("Only a pending write can receive readback evidence.")
            }
            let normalizedReconcile = rawReconcile
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard normalizedReconcile == "applied" || normalizedReconcile == "absent" else {
                throw SiteCapabilityProblem("reconcileReadback must be 'applied' or 'absent'.")
            }
            let evidence: EngramReadback = (normalizedReconcile == "applied")
                ? .applied
                : .definitivelyAbsent

            let permit = try await admit(
                profile: stored.plan.scope.profile, origin: stored.plan.scope.origin,
                package: package, phase: .reconcile, revision: original.revision
            )
            return try await withAcquiredTab(
                permit: permit,
                driver: driver,
                profile: stored.plan.scope.profile,
                explicitTabId: request.tabId,
                origin: stored.plan.scope.origin,
                entryPath: entryPath
            ) { tabId in
                let snapshot = try await driver.probeSubject(
                    tabId: tabId,
                    expectedOrigin: stored.plan.scope.origin,
                    probe: manifest.subjectProbe
                )
                guard !snapshot.signedOut else {
                    throw SiteCapabilityProblem(
                        "Cannot reconcile write plan '\(planUUID.uuidString)' while signed out of \(stored.plan.scope.origin).", outcome: .signIn
                    )
                }
                guard let liveSubject = Self.resolveWriteSubject(from: snapshot) else {
                    throw SiteCapabilityProblem("Write reconciliation requires an observable signed-in subject.")
                }
                let observedOrigin = Self.normalizedOriginOrRaw(snapshot.origin)
                let liveScope = try Self.makeLiveWriteScope(
                    profile: stored.plan.scope.profile,
                    origin: observedOrigin,
                    subject: liveSubject,
                    capability: manifest.id.rawValue,
                    revision: original.revision
                )
                guard liveScope == stored.plan.scope else {
                    throw SiteCapabilityProblem(
                        "Live viewer scope does not match write plan '\(planUUID.uuidString)' (subject_mismatch).", outcome: .wrongViewer
                    )
                }

                try await historyStore.bindViewer(permit, viewer: snapshot, nowMs: clock())
                let targetState: CapabilityReceiptState = (evidence == .applied) ? .ok : .cancelled
                let updatedReceipt = CapabilityReceipt(
                    key: stored.receipt.key,
                    capability: stored.receipt.capability,
                    revisionDigest: stored.receipt.revisionDigest,
                    profile: stored.receipt.profile,
                    origin: observedOrigin,
                    subject: snapshot.subject ?? liveSubject,
                    handle: snapshot.handle ?? stored.receipt.handle,
                    state: targetState,
                    rungUsed: stored.receipt.rungUsed,
                    degradedFrom: [],
                    inspectedCount: stored.receipt.inspectedCount,
                    output: stored.receipt.output,
                    planId: planUUID.uuidString,
                    reason: nil,
                    attachments: stored.attachmentDigests.isEmpty ? nil : stored.attachmentDigests
                )
                let reconciled = try await historyStore.reconcileCapabilityWrite(
                    permit: permit,
                    plan: stored.plan,
                    liveScope: liveScope,
                    evidence: evidence,
                    receipt: updatedReceipt,
                    nowMs: nowMs ?? clock()
                )
                deleteStagedAttachments(for: planUUID)
                return reconciled
            }
        }

        // Approved two-phase dispatch with pre-write WAL checkpoint and zero post-dispatch bailout.
        guard stored.ledgerPhase == .prepared else {
            throw SiteCapabilityProblem(
                "Write plan '\(planUUID.uuidString)' cannot dispatch from phase '\(stored.ledgerPhase.rawValue)'."
            )
        }
        guard initialNowMs < stored.plan.expiresAt else {
            deleteStagedAttachments(for: planUUID)
            throw SiteCapabilityProblem("Write plan '\(planUUID.uuidString)' has expired.")
        }

        let permit = try await admit(
            profile: stored.plan.scope.profile, origin: stored.plan.scope.origin,
            package: package, phase: .confirm
        )
        return try await withAcquiredTab(
            permit: permit,
            driver: driver,
            profile: stored.plan.scope.profile,
            explicitTabId: request.tabId,
            origin: stored.plan.scope.origin,
            entryPath: entryPath
        ) { tabId in
            let snapshot = try await driver.probeSubject(
                tabId: tabId,
                expectedOrigin: stored.plan.scope.origin,
                probe: manifest.subjectProbe
            )
            guard !snapshot.signedOut else {
                throw SiteCapabilityProblem(
                    "Cannot confirm write plan '\(planUUID.uuidString)' while signed out of \(stored.plan.scope.origin).", outcome: .signIn
                )
            }
            guard let liveSubject = Self.resolveWriteSubject(from: snapshot) else {
                throw SiteCapabilityProblem("Write confirmation requires an observable signed-in subject.")
            }
            let observedOrigin = Self.normalizedOriginOrRaw(snapshot.origin)
            let liveScope = try Self.makeLiveWriteScope(
                profile: stored.plan.scope.profile,
                origin: observedOrigin,
                subject: liveSubject,
                capability: manifest.id.rawValue,
                revision: package.revisionDigest
            )
            guard liveScope == stored.plan.scope else {
                throw SiteCapabilityProblem(
                    "Live viewer subject '\(liveScope.subject)' on '\(liveScope.origin)' does not match prepared write plan '\(planUUID.uuidString)' (subject_mismatch).", outcome: .wrongViewer
                )
            }

            try await historyStore.bindViewer(permit, viewer: snapshot, nowMs: clock())
            // Load and verify immutable staged media bytes before prompting or dispatching.
            let stagedAttachments = try loadVerifiedStagedAttachments(
                for: planUUID,
                expectedDigests: stored.attachmentDigests
            )

            let initialPreflight = try await runWritePreflight(
                package: package,
                tabId: tabId,
                observedOrigin: observedOrigin,
                snapshot: snapshot,
                params: stored.params,
                attachmentDigests: stored.attachmentDigests,
                driver: driver
            )
            if let preparedPreflight = stored.preflightOutcome {
                if initialPreflight != preparedPreflight {
                    throw SiteCapabilityProblem(
                        "Write target state changed since preparation for write plan '\(planUUID.uuidString)'."
                    )
                }
            } else if initialPreflight.resolved != nil || initialPreflight.summaryDetail != nil {
                throw SiteCapabilityProblem(
                    "Write target state changed since preparation for write plan '\(planUUID.uuidString)'."
                )
            }

            // Select the single write transport before approving or mutating ledger state.
            var chosenTransport = try await selectSingleWriteTransport(
                package: package,
                tabId: tabId,
                observedOrigin: observedOrigin,
                snapshot: snapshot,
                params: stored.params,
                planId: planUUID.uuidString,
                preflightResolved: initialPreflight.resolved,
                hasAttachments: !stagedAttachments.isEmpty,
                driver: driver
            )

            var activeSnapshot = snapshot
            var activeOrigin = observedOrigin
            var activeScope = liveScope
            var activePreflightResolved = initialPreflight.resolved
            if request.promptInWindow {
                let answer = try await driver.promptWriteApproval(
                    tabId: tabId,
                    capability: manifest.id,
                    summary: stored.summary
                )
                let postPromptNowMs = nowMs ?? clock()
                if case .notShown(let reason) = answer {
                    // The person never saw the review, so it is not a decline. Leave the plan prepared
                    // and its staged attachments in place so the agent can ask again before it expires.
                    throw SiteCapabilityProblem(Self.approvalNotShownMessage(planId: planUUID, reason: reason), outcome: .unavailable)
                }
                if answer != .approved {
                    deleteStagedAttachments(for: planUUID)
                    return try await historyStore.cancelCapabilityWrite(
                        planId: planUUID,
                        reason: "declined_in_window",
                        nowMs: postPromptNowMs
                    )
                }
                // Re-probe viewer subject and origin after interactive approval before committing dispatch.
                let postSnapshot = try await driver.probeSubject(
                    tabId: tabId,
                    expectedOrigin: stored.plan.scope.origin,
                    probe: manifest.subjectProbe
                )
                guard !postSnapshot.signedOut else {
                    throw SiteCapabilityProblem(
                        "Cannot confirm write plan '\(planUUID.uuidString)' while signed out of \(stored.plan.scope.origin).", outcome: .signIn
                    )
                }
                guard let postSubject = Self.resolveWriteSubject(from: postSnapshot) else {
                    throw SiteCapabilityProblem("Write confirmation requires an observable signed-in subject.")
                }
                let postOrigin = Self.normalizedOriginOrRaw(postSnapshot.origin)
                let postScope = try Self.makeLiveWriteScope(
                    profile: stored.plan.scope.profile,
                    origin: postOrigin,
                    subject: postSubject,
                    capability: manifest.id.rawValue,
                    revision: package.revisionDigest
                )
                guard postScope == stored.plan.scope else {
                    throw SiteCapabilityProblem(
                        "Live viewer subject '\(postScope.subject)' on '\(postScope.origin)' changed during confirmation for write plan '\(planUUID.uuidString)' (subject_mismatch).", outcome: .wrongViewer
                    )
                }
                try await historyStore.bindViewer(permit, viewer: postSnapshot, nowMs: clock())
                let postPreflight = try await runWritePreflight(
                    package: package,
                    tabId: tabId,
                    observedOrigin: postOrigin,
                    snapshot: postSnapshot,
                    params: stored.params,
                    attachmentDigests: stored.attachmentDigests,
                    driver: driver
                )
                if initialPreflight != postPreflight {
                    throw SiteCapabilityProblem(
                        "Write target state changed during confirmation for write plan '\(planUUID.uuidString)'."
                    )
                }
                chosenTransport = try await selectSingleWriteTransport(
                    package: package,
                    tabId: tabId,
                    observedOrigin: postOrigin,
                    snapshot: postSnapshot,
                    params: stored.params,
                    planId: planUUID.uuidString,
                    preflightResolved: postPreflight.resolved,
                    hasAttachments: !stagedAttachments.isEmpty,
                    driver: driver
                )
                activeSnapshot = postSnapshot
                activeOrigin = postOrigin
                activeScope = postScope
                activePreflightResolved = postPreflight.resolved
            }

            // Reviewing a plan can take minutes. Recheck the active bytes after
            // every suspension that could let an install supersede this approval.
            try Task.checkCancellation()
            guard try inspect(id: stored.capabilityId).revisionDigest == original.revision else {
                throw SiteCapabilityProblem("The operation changed. Cancel this plan and prepare a new one.", outcome: .cancelled)
            }
            let dispatchNowMs = nowMs ?? clock()
            guard dispatchNowMs < stored.plan.expiresAt else {
                deleteStagedAttachments(for: planUUID)
                throw SiteCapabilityProblem("Write plan '\(planUUID.uuidString)' expired before dispatch.")
            }

            // Durably commit EngramLedger `dispatched` checkpoint and `.unknown` receipt
            // to SQLite WAL BEFORE invoking any external write on the host driver.
            let preDispatchReceipt = CapabilityReceipt(
                key: stored.receipt.key,
                capability: manifest.id,
                revisionDigest: package.revisionDigest,
                profile: stored.plan.scope.profile,
                origin: activeOrigin,
                subject: activeSnapshot.subject ?? activeScope.subject,
                handle: activeSnapshot.handle ?? stored.receipt.handle,
                state: .unknown,
                rungUsed: chosenTransport.rung,
                degradedFrom: [],
                inspectedCount: 0,
                output: nil,
                planId: planUUID.uuidString,
                reason: "indeterminate_readback",
                attachments: stored.attachmentDigests.isEmpty ? nil : stored.attachmentDigests
            )
            try await historyStore.beginCapabilityWriteDispatch(
                plan: stored.plan,
                liveScope: activeScope,
                preDispatchReceipt: preDispatchReceipt,
                nowMs: dispatchNowMs
            )
            defer { deleteStagedAttachments(for: planUUID) }

            // Execute at most ONE rung (`writeBailoutForbidden`: never fall back after `beginDispatch`).
            var fetchPayload: JSONValue?
            var macroPayload: JSONValue?
            var domReadbackPayload: JSONValue?
            var executionParams = stored.params
            if let resolved = activePreflightResolved {
                for (key, value) in resolved where executionParams[key] == nil {
                    switch value {
                    case .string, .int, .double, .bool:
                        executionParams[key] = value
                    case .null, .array, .object:
                        break
                    }
                }
            }

            do {
                switch chosenTransport {
                case .warmFetch(let warmRequest):
                    let allowedOrigins = Self.allowedRung1Origins(
                        observedOrigin: activeOrigin,
                        rung1: manifest.rung1
                    )
                    let response = try await driver.executeWarmFetch(
                        tabId: tabId,
                        expectedOrigin: activeOrigin,
                        allowedOrigins: allowedOrigins,
                        request: warmRequest
                    )
                    if let stop = CapabilityHTTPStop(status: response.status, retryAfterMs: response.retryAfterMs) {
                        throw stop
                    }
                    guard (200..<300).contains(response.status) else {
                        throw SiteCapabilityProblem("The site did not confirm this request. Reconcile the pending change.")
                    }
                    let decodedBody = response.body.data(using: .utf8)
                        .flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
                        ?? .string(response.body)
                    if let stop = CapabilityHTTPStop.applicationError(in: decodedBody, retryAfterMs: response.retryAfterMs) { throw stop }
                    fetchPayload = .object([
                        "status": .int(Int64(response.status)),
                        "mimeType": .string(response.mimeType),
                        "body": decodedBody,
                        "rawBody": .string(response.body),
                    ])
                case .uiMacro:
                    macroPayload = try await driver.executeUIMacro(
                        tabId: tabId,
                        origin: activeOrigin,
                        steps: manifest.rung2Steps,
                        params: executionParams,
                        attachments: stagedAttachments,
                        domExtractorJS: manifest.rung2DomExtractorJS
                    )
                }

                if let readbackScript = manifest.writeReadbackDomJS, !readbackScript.isEmpty {
                    domReadbackPayload = try await driver.readbackWriteDom(
                        tabId: tabId,
                        script: readbackScript,
                        params: executionParams
                    )
                }

                let readbackInput = Self.buildReadbackPayload(
                    rung: chosenTransport.rung,
                    fetchPayload: fetchPayload,
                    domPayload: domReadbackPayload,
                    macroPayload: macroPayload
                )
                let verified = try evaluateTransform(
                    package: package,
                    mode: "verify_readback",
                    params: stored.params,
                    payload: readbackInput
                )
                let parsed = Self.parseReadbackVerification(verified)
                let scrubbedOutput = parsed.output.map(Self.scrubSecrets)
                let settleNowMs = nowMs ?? clock()

                switch parsed.evidence {
                case .applied:
                    let okReceipt = CapabilityReceipt(
                        key: stored.receipt.key,
                        capability: manifest.id,
                        revisionDigest: package.revisionDigest,
                        profile: stored.plan.scope.profile,
                        origin: activeOrigin,
                        subject: activeSnapshot.subject ?? activeScope.subject,
                        handle: activeSnapshot.handle ?? stored.receipt.handle,
                        state: .ok,
                        rungUsed: chosenTransport.rung,
                        degradedFrom: [],
                        inspectedCount: 1,
                        output: scrubbedOutput,
                        planId: planUUID.uuidString,
                        reason: nil,
                        attachments: stored.attachmentDigests.isEmpty ? nil : stored.attachmentDigests
                    )
                    return try await historyStore.reconcileCapabilityWrite(
                        permit: permit,
                        plan: stored.plan,
                        liveScope: activeScope,
                        evidence: .applied,
                        receipt: okReceipt,
                        nowMs: settleNowMs
                    )

                case .definitivelyAbsent:
                    let absentReceipt = CapabilityReceipt(
                        key: stored.receipt.key,
                        capability: manifest.id,
                        revisionDigest: package.revisionDigest,
                        profile: stored.plan.scope.profile,
                        origin: activeOrigin,
                        subject: activeSnapshot.subject ?? activeScope.subject,
                        handle: activeSnapshot.handle ?? stored.receipt.handle,
                        state: .failed,
                        rungUsed: chosenTransport.rung,
                        degradedFrom: [],
                        inspectedCount: 1,
                        output: scrubbedOutput,
                        planId: planUUID.uuidString,
                        reason: "readback_absent",
                        attachments: stored.attachmentDigests.isEmpty ? nil : stored.attachmentDigests
                    )
                    return try await historyStore.reconcileCapabilityWrite(
                        permit: permit,
                        plan: stored.plan,
                        liveScope: activeScope,
                        evidence: .definitivelyAbsent,
                        receipt: absentReceipt,
                        nowMs: settleNowMs
                    )

                case .unknown:
                    try await historyStore.reserveStop(permit, outcome: .unknown, retryAfterMs: nil, nowMs: clock())
                    let unknownReceipt = CapabilityReceipt(
                        key: stored.receipt.key,
                        capability: manifest.id,
                        revisionDigest: package.revisionDigest,
                        profile: stored.plan.scope.profile,
                        origin: activeOrigin,
                        subject: activeSnapshot.subject ?? activeScope.subject,
                        handle: activeSnapshot.handle ?? stored.receipt.handle,
                        state: .unknown,
                        rungUsed: chosenTransport.rung,
                        degradedFrom: [],
                        inspectedCount: 0,
                        output: scrubbedOutput,
                        planId: planUUID.uuidString,
                        reason: "indeterminate_readback",
                        attachments: stored.attachmentDigests.isEmpty ? nil : stored.attachmentDigests
                    )
                    return try await historyStore.reconcileCapabilityWrite(
                        permit: permit,
                        plan: stored.plan,
                        liveScope: activeScope,
                        evidence: .unknown,
                        receipt: unknownReceipt,
                        nowMs: settleNowMs
                    )
                }
            } catch is CancellationError {
                // The caller was interrupted, but the durable fence means the
                // provider may have received the action.
                throw InterruptedDispatch()
            } catch {
                let settleNowMs = nowMs ?? clock()
                let stop = error as? CapabilityHTTPStop
                try await historyStore.reserveStop(
                    // The action may have reached the provider. Keep the longer
                    // uncertainty delay even if the service reports a shorter outage.
                    permit, outcome: .unknown,
                    retryAfterMs: stop?.retryAfterMs, nowMs: clock()
                )
                let indeterminateReceipt = CapabilityReceipt(
                    key: stored.receipt.key,
                    capability: manifest.id,
                    revisionDigest: package.revisionDigest,
                    profile: stored.plan.scope.profile,
                    origin: activeOrigin,
                    subject: activeSnapshot.subject ?? activeScope.subject,
                    handle: activeSnapshot.handle ?? stored.receipt.handle,
                    state: .unknown,
                    rungUsed: chosenTransport.rung,
                    degradedFrom: [],
                    inspectedCount: 0,
                    output: nil,
                    planId: planUUID.uuidString,
                    reason: stop?.reason ?? "indeterminate_readback",
                    retryAfterMs: stop?.retryAfterMs,
                    attachments: stored.attachmentDigests.isEmpty ? nil : stored.attachmentDigests
                )
                return try await historyStore.reconcileCapabilityWrite(
                    permit: permit,
                    plan: stored.plan,
                    liveScope: activeScope,
                    evidence: .unknown,
                    receipt: indeterminateReceipt,
                    nowMs: settleNowMs
                )
            }
        }
    }

    // MARK: - Private Execution Helpers

    private func runWritePreflight(
        package: CapabilityPackage,
        tabId: String,
        observedOrigin: String,
        snapshot: ViewerSubjectSnapshot,
        params: [String: JSONValue],
        attachmentDigests: [CapabilityAttachmentDigest],
        driver: any SiteCapabilityHostDriver
    ) async throws -> WritePreflightOutcome {
        guard let preflightScript = package.manifest.writePreflightDomJS,
              !preflightScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return WritePreflightOutcome(resolved: nil, summaryDetail: nil)
        }
        let domPayload = try await driver.readbackWriteDom(
            tabId: tabId,
            script: preflightScript,
            params: params
        )
        let attachmentValues: [JSONValue] = attachmentDigests.map { digest in
            .object([
                "filename": .string(digest.filename),
                "mimeType": .string(digest.mimeType),
                "byteLength": .int(Int64(digest.byteLength)),
                "sha256": .string(digest.sha256),
            ])
        }
        let payload: JSONValue = .object([
            "origin": .string(observedOrigin),
            "viewerHandle": snapshot.handle.map(JSONValue.string) ?? .null,
            "viewerSubject": snapshot.subject.map(JSONValue.string) ?? .null,
            "dom": domPayload,
            "attachmentCount": .int(Int64(attachmentDigests.count)),
            "attachments": .array(attachmentValues),
        ])
        let result = try evaluateTransform(
            package: package,
            mode: "verify_preflight",
            params: params,
            payload: payload
        )
        guard result["ok"]?.boolValue == true else {
            let reason = result["reason"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SiteCapabilityProblem(
                (reason?.isEmpty == false ? reason! : nil)
                    ?? "Write preflight check failed for '\(package.manifest.id)'."
            )
        }
        let resolved = result["resolved"]?.objectValue
        let rawDetail = result["summaryDetail"]?.stringValue
        let sanitizedDetail = rawDetail.flatMap { raw -> String? in
            let cleaned = raw
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            return ToolOutputCap.utf8SafePrefix(cleaned, maxBytes: 240)
        }
        return WritePreflightOutcome(resolved: resolved, summaryDetail: sanitizedDetail)
    }

    private func stagedAttachmentsFileURL(for planId: UUID) -> URL {
        stagedAttachmentsRootURL.appendingPathComponent(
            "\(planId.uuidString.lowercased()).json",
            isDirectory: false
        )
    }

    private func saveStagedAttachments(_ attachments: [CapabilityAttachment], for planId: UUID) throws {
        try Self.ensurePrivateDirectory(stagedAttachmentsRootURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let encoded = try encoder.encode(attachments)
        try Self.writeAtomicPrivateFile(
            encoded,
            named: "\(planId.uuidString.lowercased()).json",
            in: stagedAttachmentsRootURL
        )
    }

    private func loadVerifiedStagedAttachments(
        for planId: UUID,
        expectedDigests: [CapabilityAttachmentDigest]
    ) throws -> [CapabilityAttachment] {
        guard !expectedDigests.isEmpty else {
            return []
        }
        guard try !Self.isSymbolicLink(at: stagedAttachmentsRootURL) else {
            throw SiteCapabilityProblem(
                "Refusing to read symbolic link attachment staging directory for write plan '\(planId.uuidString)'."
            )
        }
        let fileURL = stagedAttachmentsFileURL(for: planId)
        let maxStagedBytes = 24 * 1024 * 1024
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT {
                throw SiteCapabilityProblem(
                    "Staged media attachments for write plan '\(planId.uuidString)' are missing."
                )
            }
            if err == ELOOP {
                throw SiteCapabilityProblem(
                    "Refusing to read symbolic link attachment staging file for write plan '\(planId.uuidString)'."
                )
            }
            throw SiteCapabilityProblem(
                "Cannot open staged media attachments for write plan '\(planId.uuidString)'."
            )
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= Int64(maxStagedBytes)
        else {
            throw SiteCapabilityProblem(
                "Staged media attachment file for write plan '\(planId.uuidString)' is not a valid regular file within size bounds."
            )
        }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n < 0 {
                throw SiteCapabilityProblem(
                    "Failed reading staged media attachments for write plan '\(planId.uuidString)'."
                )
            }
            if n == 0 { break }
            if data.count + n > maxStagedBytes {
                throw SiteCapabilityProblem(
                    "Staged media attachment file for write plan '\(planId.uuidString)' exceeded size cap."
                )
            }
            data.append(contentsOf: buf[0..<n])
        }

        let decoded: [CapabilityAttachment]
        do {
            decoded = try JSONDecoder().decode([CapabilityAttachment].self, from: data)
        } catch {
            throw SiteCapabilityProblem(
                "Staged media attachments for write plan '\(planId.uuidString)' are unreadable."
            )
        }
        let validated = try CapabilityAttachment.validateBatch(decoded)
        guard validated.map(\.digest) == expectedDigests else {
            throw SiteCapabilityProblem(
                "Staged media attachments for write plan '\(planId.uuidString)' do not match the prepared plan digests."
            )
        }
        return validated
    }

    private func deleteStagedAttachments(for planId: UUID) {
        let fileURL = stagedAttachmentsFileURL(for: planId)
        unlink(fileURL.path)
    }

    private func pruneExpiredStagedAttachments(nowMs: UInt64) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stagedAttachmentsRootURL.path),
              (try? Self.isSymbolicLink(at: stagedAttachmentsRootURL)) != true,
              let entries = try? fm.contentsOfDirectory(
                  at: stagedAttachmentsRootURL,
                  includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
                  options: [.skipsHiddenFiles]
              )
        else {
            return
        }
        let cutoffSeconds = Double(nowMs) / 1000.0 - Double(Self.writePlanTTLMs * 2) / 1000.0
        for entry in entries where entry.pathExtension == "json" {
            if let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey]),
               values.isSymbolicLink != true,
               let modDate = values.contentModificationDate,
               modDate.timeIntervalSince1970 < cutoffSeconds
            {
                unlink(entry.path)
            }
        }
    }

    private enum ChosenWriteTransport: Sendable {
        case warmFetch(WarmFetchRequest)
        case uiMacro

        var rung: CapabilityRung {
            switch self {
            case .warmFetch: return .warmFetch
            case .uiMacro: return .uiMacro
            }
        }
    }

    private func selectSingleWriteTransport(
        package: CapabilityPackage,
        tabId: String,
        observedOrigin: String,
        snapshot: ViewerSubjectSnapshot,
        params: [String: JSONValue],
        planId: String,
        preflightResolved: [String: JSONValue]?,
        hasAttachments: Bool,
        driver: any SiteCapabilityHostDriver
    ) async throws -> ChosenWriteTransport {
        let manifest = package.manifest
        if !hasAttachments, let rung1 = manifest.rung1, rung1.warmFetchEnabled {
            let allowedOrigins = Self.allowedRung1Origins(
                observedOrigin: observedOrigin,
                rung1: rung1
            )
            let queryId = try await resolveGraphQLQueryId(
                rung1: rung1,
                tabId: tabId,
                driver: driver
            )
            let buildPayload: JSONValue = .object([
                "origin": .string(observedOrigin),
                "allowedApiOrigins": .array(rung1.allowedApiOrigins.map(JSONValue.string)),
                "queryId": queryId.map(JSONValue.string) ?? .null,
                "operationName": rung1.graphqlOperationName.map(JSONValue.string) ?? .null,
                "subject": snapshot.subject.map(JSONValue.string) ?? .null,
                "handle": snapshot.handle.map(JSONValue.string) ?? .null,
                "planId": .string(planId),
                "preflight": preflightResolved.map(JSONValue.object) ?? .null,
            ])
            if let built = try? evaluateTransform(
                package: package,
                mode: "build_fetch",
                params: params,
                payload: buildPayload
            ),
               let warmRequest = Self.parseWarmFetchDescriptor(
                   built,
                   defaultCookieMirrors: rung1.cookieMirrors,
                   allowedOrigins: allowedOrigins
               )
            {
                return .warmFetch(warmRequest)
            }
        }

        if !manifest.rung2Steps.isEmpty || (manifest.rung2DomExtractorJS?.isEmpty == false) {
            return .uiMacro
        }

        throw SiteCapabilityProblem(
            "Capability '\(manifest.id)' has no executable write transport."
        )
    }

    private func resolveGraphQLQueryId(
        rung1: Rung1Spec,
        tabId: String,
        driver: any SiteCapabilityHostDriver
    ) async throws -> String? {
        if let operationName = rung1.graphqlOperationName, !operationName.isEmpty {
            do {
                if let discovered = try await driver.discoverGraphQLQueryId(
                    tabId: tabId,
                    operationName: operationName,
                    bundleGlobals: rung1.graphqlBundleGlobals
                )?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !discovered.isEmpty
                {
                    return discovered
                }
            } catch let stop as CapabilityHTTPStop {
                throw stop
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Fall back to static queryId if live bundle inspection fails.
            }
        }
        if let fallback = rung1.fallbackQueryId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallback.isEmpty
        {
            return fallback
        }
        return nil
    }

    private func evaluateTransform(
        package: CapabilityPackage,
        mode: String,
        params: [String: JSONValue],
        payload: JSONValue
    ) throws -> JSONValue {
        let envelope: JSONValue = .object([
            "mode": .string(mode),
            "capability": .string(package.manifest.id.rawValue),
            "params": .object(params),
            "payload": payload,
        ])
        return try transformEvaluator(package.moduleSource, envelope)
    }

    private func project(
        package: CapabilityPackage, params: [String: JSONValue], payload: JSONValue,
        rung: CapabilityRung, permit: CapabilityPermit
    ) async throws -> (inspectedCount: Int, output: JSONValue)? {
        let result: (inspectedCount: Int, output: JSONValue)?
        do {
            let value = try evaluateTransform(
                package: package, mode: rung == .uiMacro ? "project_dom" : "project_network",
                params: params, payload: payload
            )
            result = Self.extractProjection(from: value)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            result = nil
        }
        let check = CapabilityProjection(rung: rung, payload: payload, accepted: result != nil)
        try await historyStore.noteProjection(check, for: permit)
        return result
    }

    public func health(profile: String) async throws -> [CapabilityHealth] {
        try await historyStore.operationHealth(profile: Self.validateProfile(profile), nowMs: clock())
    }

    /// Scaffolding reads the open page passively unless a caller requests scrolling.
    /// Record active collection separately from running a provider package.
    public func withCaptureScroll(
        profile: String, origin: String, capability: CapabilityId,
        scroll: @MainActor @Sendable () async throws -> Void
    ) async throws {
        let permit = try await admit(
            profile: profile, origin: origin, capability: capability, phase: .capture,
            revision: LearnedWorkflow.digest("vapor-browser:scroll-capture:1")
        )
        do {
            try await scroll()
        } catch {
            try await historyStore.finishOperation(
                permit, outcome: CapabilityOutcome.classify(error), degraded: false,
                retryAfterMs: (error as? CapabilityHTTPStop)?.retryAfterMs, nowMs: clock()
            )
            throw error
        }
        try await historyStore.finishOperation(
            permit, outcome: .success, degraded: false, retryAfterMs: nil, nowMs: clock()
        )
    }

    private func admit(
        profile: String, origin: String, package: CapabilityPackage, phase: CapabilityPhase,
        revision: String? = nil
    ) async throws -> CapabilityPermit {
        try await admit(
            profile: profile, origin: origin, capability: package.manifest.id,
            phase: phase, revision: revision ?? package.revisionDigest
        )
    }

    private func admit(
        profile: String, origin: String, capability: CapabilityId, phase: CapabilityPhase, revision: String
    ) async throws -> CapabilityPermit {
        func start() async throws -> CapabilityPermit {
            try Task.checkCancellation()
            return try await historyStore.beginOperation(
                profile: profile, origin: origin, capability: capability,
                revision: revision, phase: phase, nowMs: clock(), policy: pacing
            )
        }
        do { return try await start() }
        catch let deferred as CapabilityDeferral {
            // Space consecutive commands once. Contention and site cooldowns go
            // back to the caller without opening a tab or consuming its key.
            guard deferred.spacingOnly, let delay = deferred.retryAfterMs, delay <= 5_000 else { throw deferred }
            try await Task.sleep(for: .milliseconds(delay))
            return try await start()
        }
    }

    private struct InterruptedDispatch: Error {}

    /// Probes the viewer before a read or a write preparation hands the tab to the person.
    /// A single-page app can show a sign-in form or redirect through a sign-in origin for a
    /// moment while it loads. A sign-in handoff also pauses reads on the site, so a page that looks
    /// signed out gets one settle interval and a second probe. The second probe overrides the
    /// first only when it finds a signed-in page on an allowed origin. A page that moved to an
    /// unknown origin, or that looks signed out again, keeps the first result and its handoff.
    private func settledSubject(
        driver: any SiteCapabilityHostDriver,
        tabId: String,
        expectedOrigin: String,
        allowedOrigins: [String],
        probe: SubjectProbeSpec?
    ) async throws -> ViewerSubjectSnapshot {
        let first = try await driver.probeSubject(tabId: tabId, expectedOrigin: expectedOrigin, probe: probe)
        let onSignedOutOrigin = probe?.signedOutOrigins.contains(Self.normalizedOriginOrRaw(first.origin)) == true
        guard first.signedOut || onSignedOutOrigin else { return first }
        let delay = pacing.signedOutSettleMs
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        try Task.checkCancellation()
        let second = try await driver.probeSubject(tabId: tabId, expectedOrigin: expectedOrigin, probe: probe)
        let settledSignedIn = !second.signedOut
            && allowedOrigins.contains(Self.normalizedOriginOrRaw(second.origin))
        return settledSignedIn ? second : first
    }

    private func withAcquiredTab(
        permit: CapabilityPermit,
        driver: any SiteCapabilityHostDriver,
        profile: String,
        explicitTabId: String?,
        origin: String,
        entryPath: String?,
        onFailure: ((any Error) async throws -> CapabilityReceipt?)? = nil,
        operation: (String) async throws -> CapabilityReceipt
    ) async throws -> CapabilityReceipt {
        var temporary: String?
        let receipt: CapabilityReceipt
        do {
            try Task.checkCancellation()
            let acquired = try await driver.acquireTab(
                profile: profile, explicitTabId: explicitTabId, origin: origin, entryPath: entryPath
            )
            if acquired.openedTemporary { temporary = acquired.tabId }
            try Task.checkCancellation()
            receipt = try await operation(acquired.tabId)
        } catch {
            let interrupted = error is InterruptedDispatch
            let outcome: CapabilityOutcome = interrupted ? .unknown : .classify(error)
            let retry = (error as? CapabilityHTTPStop)?.retryAfterMs
            // A failure receipt must never outlive the delay that protects a
            // fresh key. Reserve the delay before tab cleanup or ledger writes.
            do {
                try await historyStore.reserveStop(permit, outcome: outcome, retryAfterMs: retry, nowMs: clock())
            } catch {
                if let temporary { await driver.releaseTemporaryTab(tabId: temporary) }
                throw error
            }
            if let temporary { await driver.releaseTemporaryTab(tabId: temporary) }
            let failed = try await onFailure?(error)
            try await historyStore.finishOperation(
                permit, outcome: outcome, degraded: false, retryAfterMs: retry, nowMs: clock()
            )
            if interrupted { throw CancellationError() }
            if let failed { return failed }
            throw error
        }
        if let temporary, receipt.state != .handoffRequired { await driver.releaseTemporaryTab(tabId: temporary) }
        try await historyStore.finishOperation(
            permit, outcome: CapabilityOutcome.classify(receipt), degraded: !receipt.degradedFrom.isEmpty,
            retryAfterMs: receipt.retryAfterMs, nowMs: clock()
        )
        return receipt
    }

    // MARK: - Filesystem Validation & Package Persistence

    private struct PackageDirectories {
        let root: URL
        let domain: URL
        let package: URL
    }

    private func resolvedPackageDirectories(for id: CapabilityId) throws -> PackageDirectories {
        let validated = try CapabilityId(validating: id.rawValue)
        let rootURL = capabilitiesRootURL.standardizedFileURL
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        let domainURL = rootURL
            .appendingPathComponent(validated.domain, isDirectory: true)
            .standardizedFileURL
        let packageURL = domainURL
            .appendingPathComponent(validated.rawValue, isDirectory: true)
            .standardizedFileURL

        guard domainURL.path.hasPrefix(rootPrefix),
              packageURL.path.hasPrefix(rootPrefix),
              packageURL.deletingLastPathComponent().path == domainURL.path,
              domainURL.deletingLastPathComponent().path == rootURL.path
        else {
            throw SiteCapabilityProblem(
                "Capability '\(validated.rawValue)' resolves outside the capability directory."
            )
        }
        return PackageDirectories(root: rootURL, domain: domainURL, package: packageURL)
    }

    private func loadUserPackageIfPresent(id: CapabilityId) throws -> CapabilityPackage? {
        let root = try resolvedPackageDirectories(for: id).root
        guard let directory = try CapabilityDirectory(root: root, id: id, writing: false) else { return nil }
        return try localState(directory).package(id: id, bundled: builtInPackagesById[id])
    }

    private static func matchesDomain(_ manifest: CapabilityManifest, filter: String) -> Bool {
        manifest.id.domain == filter || manifest.allowedOrigins.contains { originMatchesDomain($0, filter: filter) }
    }

    /// An alias can use a different domain in its ID. Consult blocked files only
    /// to report the original failure, never to select or execute a package.
    private func blockedPackageMatches(_ id: CapabilityId, domain: String, root: URL) -> Bool {
        if id.domain == domain { return true }
        if let shipped = builtInPackagesById[id], Self.matchesDomain(shipped.manifest, filter: domain) { return true }
        guard let directory = try? CapabilityDirectory(root: root, id: id, writing: false) else { return false }
        if let bytes = try? directory.read(CapabilityDirectory.active),
           let saved = try? JSONDecoder().decode(CapabilityRepair.Snapshot.self, from: bytes) {
            switch saved.selection {
            case .personal(let package), .repaired(let package, _):
                return package.manifest.id == id && Self.matchesDomain(package.manifest, filter: domain)
            case .restored: return false
            }
        }
        guard let bytes = try? directory.read("manifest.json"),
              let manifest = try? JSONDecoder().decode(CapabilityManifest.self, from: bytes), manifest.id == id
        else { return false }
        return Self.matchesDomain(manifest, filter: domain)
    }

    private func loadAllUserPackages(domain: String?) throws -> [CapabilityPackage] {
        let fm = FileManager.default
        let rootURL = capabilitiesRootURL.standardizedFileURL
        guard fm.fileExists(atPath: rootURL.path) else {
            return []
        }
        guard try !Self.isSymbolicLink(at: rootURL) else {
            throw SiteCapabilityProblem("Capabilities root directory must not be a symbolic link.")
        }

        let domainEntries = try fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        var loaded: [CapabilityPackage] = []
        for domainURL in domainEntries {
            if (try? Self.isSymbolicLink(at: domainURL)) == true { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: domainURL.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            let domainName = domainURL.lastPathComponent
            let packageEntries = (try? fm.contentsOfDirectory(
                at: domainURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for packageURL in packageEntries {
                guard let id = try? CapabilityId(validating: packageURL.lastPathComponent),
                      id.domain == domainName
                else {
                    continue
                }
                do {
                    if let package = try loadUserPackageIfPresent(id: id) { loaded.append(package) }
                } catch {
                    guard let domain, !domain.isEmpty, !blockedPackageMatches(id, domain: domain, root: rootURL)
                    else { throw error }
                }
            }
        }
        return loaded
    }

    private nonisolated static func isSymbolicLink(at url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return values.isSymbolicLink == true
    }

    private nonisolated static func ensurePrivateDirectory(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if try isSymbolicLink(at: url) {
            throw SiteCapabilityProblem("Refusing to use symbolic link directory '\(url.lastPathComponent)'.")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private nonisolated static func writeAtomicPrivateFile(
        _ data: Data,
        named filename: String,
        in directoryURL: URL
    ) throws {
        let tempName = ".\(filename).tmp-\(UUID().uuidString.lowercased())"
        let tempURL = directoryURL.appendingPathComponent(tempName, isDirectory: false)
        let destinationURL = directoryURL.appendingPathComponent(filename, isDirectory: false)

        let fd = open(
            tempURL.path,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        guard fd >= 0 else {
            throw SiteCapabilityProblem("Cannot create temporary capability file '\(filename)'.")
        }
        var fdClosed = false
        defer {
            if !fdClosed {
                close(fd)
            }
            unlink(tempURL.path)
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    throw SiteCapabilityProblem("Failed writing capability file '\(filename)'.")
                }
                written += count
            }
        }
        guard fchmod(fd, 0o600) == 0, fsync(fd) == 0 else {
            throw SiteCapabilityProblem("Failed syncing capability file '\(filename)'.")
        }
        fdClosed = true
        close(fd)

        guard rename(tempURL.path, destinationURL.path) == 0 else {
            throw SiteCapabilityProblem("Failed committing capability file '\(filename)'.")
        }
    }

    // MARK: - Pure Validation & Parsing Helpers

    private nonisolated static func validateReceiptKey(_ key: String) throws {
        guard LearnedWorkflow.isDigest(key) else {
            throw SiteCapabilityProblem("Receipt key must be a 64-character lowercase hex digest.")
        }
    }

    private nonisolated static func validateProfile(_ rawProfile: String) throws -> String {
        do {
            return try StoreId.normalizeProfile(rawProfile)
        } catch {
            throw SiteCapabilityProblem(error.localizedDescription)
        }
    }

    private nonisolated static func mergedFixtureParameters(
        manifest: CapabilityManifest,
        supplied: [String: JSONValue]
    ) -> [String: JSONValue] {
        var resolved = supplied
        for spec in manifest.parameters where resolved[spec.name] == nil {
            if let defaultValue = spec.defaultValue {
                resolved[spec.name] = defaultValue
            }
        }
        return resolved
    }

    private nonisolated static func resolveParameters(
        manifest: CapabilityManifest,
        supplied: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        let specsByName = Dictionary(uniqueKeysWithValues: manifest.parameters.map { ($0.name, $0) })
        for key in supplied.keys where specsByName[key] == nil {
            throw SiteCapabilityProblem(
                "Unknown parameter '\(key)' for capability '\(manifest.id)'."
            )
        }

        var resolved: [String: JSONValue] = [:]
        for spec in manifest.parameters {
            let candidate: JSONValue?
            if let value = supplied[spec.name], value != .null {
                candidate = value
            } else {
                candidate = spec.defaultValue
            }

            guard let value = candidate, value != .null else {
                if spec.required {
                    throw SiteCapabilityProblem(
                        "Missing required parameter '\(spec.name)' for capability '\(manifest.id)'."
                    )
                }
                continue
            }

            resolved[spec.name] = try coerceParameter(
                value,
                spec: spec,
                capability: manifest.id
            )
        }

        try validateRepeatGroupParameters(manifest: manifest, resolved: resolved)
        return resolved
    }

    private nonisolated static func validateRepeatGroupParameters(
        manifest: CapabilityManifest,
        resolved: [String: JSONValue]
    ) throws {
        var repeatSteps: [CapabilityUIStep] = []
        if let pre = manifest.rung1?.tapPreSteps {
            repeatSteps.append(contentsOf: pre.filter { $0.kind == .repeatGroup })
        }
        repeatSteps.append(contentsOf: manifest.rung2Steps.filter { $0.kind == .repeatGroup })

        for step in repeatSteps {
            guard let paramName = step.paramName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !paramName.isEmpty
            else {
                continue
            }
            let hasGuard = (step.whenParam?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            if hasGuard, let whenParam = step.whenParam?.trimmingCharacters(in: .whitespacesAndNewlines) {
                // If the guard targets a declared parameter and evaluates false right now, skip enforcing bounds.
                let isDeclared = manifest.parameters.contains { $0.name == whenParam }
                if isDeclared && !parameterMatchesGuard(params: resolved, whenParam: whenParam, whenEquals: step.whenEquals) {
                    continue
                }
            }
            guard let rawVal = resolved[paramName] else {
                if !hasGuard {
                    throw SiteCapabilityProblem(
                        "Missing required array parameter '\(paramName)' for repeat_group on '\(manifest.id)'."
                    )
                }
                continue
            }
            guard case .array(let items) = rawVal else {
                throw SiteCapabilityProblem(
                    "Parameter '\(paramName)' on '\(manifest.id)' must be a JSON array of strings for repeat_group."
                )
            }
            guard (1...25).contains(items.count) else {
                throw SiteCapabilityProblem(
                    "Parameter '\(paramName)' on '\(manifest.id)' must contain between 1 and 25 items for repeat_group (got \(items.count))."
                )
            }
            for item in items {
                guard case .string(let s) = item else {
                    throw SiteCapabilityProblem(
                        "Parameter '\(paramName)' on '\(manifest.id)' must contain only strings for repeat_group."
                    )
                }
                guard s.utf8.count <= 8_192 else {
                    throw SiteCapabilityProblem(
                        "Item in parameter '\(paramName)' on '\(manifest.id)' exceeds the 8,192-byte repeat_group ceiling."
                    )
                }
            }
        }
    }

    private nonisolated static func parameterMatchesGuard(
        params: [String: JSONValue],
        whenParam: String,
        whenEquals: String?
    ) -> Bool {
        guard let val = params[whenParam] else { return false }
        if case .array(let items) = val {
            guard whenEquals == nil else { return false }
            return !items.isEmpty
        }
        guard let scalar = scalarString(from: val)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !scalar.isEmpty
        else {
            return false
        }
        if let expected = whenEquals {
            return scalar.lowercased() == expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return true
    }

    private nonisolated static func coerceParameter(
        _ value: JSONValue,
        spec: CapabilityParamSpec,
        capability: CapabilityId
    ) throws -> JSONValue {
        switch spec.type {
        case .string:
            guard case .string(let rawString) = value else {
                throw SiteCapabilityProblem(
                    "Parameter '\(spec.name)' on '\(capability)' expects a string."
                )
            }
            if let allowedValues = spec.allowedValues, !allowedValues.isEmpty {
                let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let canonical = allowedValues.first(where: {
                    $0.caseInsensitiveCompare(trimmed) == .orderedSame
                }) else {
                    throw SiteCapabilityProblem(
                        "Parameter '\(spec.name)' on '\(capability)' must be one of: \(allowedValues.joined(separator: ", "))."
                    )
                }
                return .string(canonical)
            }
            return value
        case .integer:
            switch value {
            case .int:
                return value
            case .double(let number)
                where number.isFinite
                    && number.rounded() == number
                    && number >= Double(Int64.min)
                    && number < Double(Int64.max):
                return .int(Int64(number))
            default:
                throw SiteCapabilityProblem(
                    "Parameter '\(spec.name)' on '\(capability)' expects an integer."
                )
            }
        case .number:
            guard let number = value.doubleValue, number.isFinite else {
                throw SiteCapabilityProblem(
                    "Parameter '\(spec.name)' on '\(capability)' expects a finite number."
                )
            }
            return value
        case .boolean:
            guard case .bool = value else {
                throw SiteCapabilityProblem(
                    "Parameter '\(spec.name)' on '\(capability)' expects a boolean."
                )
            }
            return value
        case .array:
            guard case .array(let elements) = value else {
                throw SiteCapabilityProblem(
                    "Parameter '\(spec.name)' on '\(capability)' expects an array of strings."
                )
            }
            guard elements.count <= 50 else {
                throw SiteCapabilityProblem(
                    "Parameter '\(spec.name)' on '\(capability)' exceeds the 50-item array ceiling."
                )
            }
            var normalized: [JSONValue] = []
            normalized.reserveCapacity(elements.count)
            for element in elements {
                guard case .string(let itemStr) = element else {
                    throw SiteCapabilityProblem(
                        "Parameter '\(spec.name)' on '\(capability)' expects an array of strings."
                    )
                }
                if let allowedValues = spec.allowedValues, !allowedValues.isEmpty {
                    let trimmed = itemStr.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let canonical = allowedValues.first(where: {
                        $0.caseInsensitiveCompare(trimmed) == .orderedSame
                    }) else {
                        throw SiteCapabilityProblem(
                            "Element '\(itemStr)' in parameter '\(spec.name)' on '\(capability)' must be one of: \(allowedValues.joined(separator: ", "))."
                        )
                    }
                    normalized.append(.string(canonical))
                } else {
                    normalized.append(.string(itemStr))
                }
            }
            return .array(normalized)
        }
    }

    private struct RequestSignaturePayload: Encodable {
        let capability: String
        let revisionDigest: String
        let profile: String
        let params: [String: JSONValue]
        let expectedSubject: String?
        let attachments: [CapabilityAttachmentDigest]?
    }

    nonisolated static func requestSignature(
        capability: CapabilityId,
        revisionDigest: String,
        profile: String,
        params: [String: JSONValue],
        expectedSubject: String? = nil,
        attachments: [CapabilityAttachmentDigest] = []
    ) throws -> String {
        let payload = RequestSignaturePayload(
            capability: capability.rawValue,
            revisionDigest: revisionDigest,
            profile: profile,
            params: params,
            expectedSubject: expectedSubject,
            attachments: attachments.isEmpty ? nil : attachments
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(payload)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static let unreservedPathCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    nonisolated static func resolveEntryPath(
        manifest: CapabilityManifest,
        params: [String: JSONValue]
    ) throws -> String? {
        for rule in manifest.entryPathRules {
            let primaryMatches = parameterMatchesGuard(
                params: params,
                whenParam: rule.whenParamPresent,
                whenEquals: rule.whenParamEquals
            )
            let secondaryMatches: Bool
            if let alsoParam = rule.whenAlsoParamPresent {
                secondaryMatches = parameterMatchesGuard(
                    params: params,
                    whenParam: alsoParam,
                    whenEquals: rule.whenAlsoParamEquals
                )
            } else {
                secondaryMatches = true
            }
            if primaryMatches && secondaryMatches {
                return try interpolatePathTemplate(rule.pathTemplate, params: params)
            }
        }
        return try interpolatePathTemplate(manifest.entryPathTemplate, params: params)
    }

    private nonisolated static func allowedRung1Origins(
        observedOrigin: String,
        rung1: Rung1Spec?
    ) -> Set<String> {
        var origins: Set<String> = [observedOrigin]
        if let rung1 {
            for raw in rung1.allowedApiOrigins {
                let candidate = normalizedOriginOrRaw(raw)
                if SiteCapabilityOriginPolicy.isSameSiteOrLoopback(
                    baseOrigin: observedOrigin,
                    candidateOrigin: candidate
                ) {
                    origins.insert(candidate)
                }
            }
        }
        return origins
    }

    private nonisolated static func resolvedTapScrollPages(
        rung1: Rung1Spec,
        params: [String: JSONValue]
    ) -> Int {
        if let paramName = rung1.tapScrollPagesParam, let val = params[paramName] {
            if let intVal = val.intValue {
                return min(max(Int(clamping: intVal), 0), 50)
            }
            if let strVal = val.stringValue, let parsed = Int(strVal) {
                return min(max(parsed, 0), 50)
            }
        }
        return min(max(rung1.tapScrollPages, 0), 50)
    }

    private nonisolated static func interpolatePathTemplate(
        _ template: String?,
        params: [String: JSONValue]
    ) throws -> String? {
        guard let template, !template.isEmpty else { return nil }
        var output = ""
        var cursor = template.startIndex

        while let openRange = template.range(of: "{{", range: cursor..<template.endIndex) {
            output.append(contentsOf: template[cursor..<openRange.lowerBound])
            guard let closeRange = template.range(
                of: "}}",
                range: openRange.upperBound..<template.endIndex
            ) else {
                throw SiteCapabilityProblem("Unclosed '{{' placeholder in entryPathTemplate.")
            }
            let paramName = String(template[openRange.upperBound..<closeRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let paramValue = params[paramName],
                  let rawText = scalarString(from: paramValue),
                  !rawText.isEmpty
            else {
                throw SiteCapabilityProblem(
                    "Missing path template parameter '\(paramName)'."
                )
            }
            output.append(encodePathSegment(rawText))
            cursor = closeRange.upperBound
        }
        output.append(contentsOf: template[cursor..<template.endIndex])

        guard Self.isSafeSameOriginRelativePath(output) else {
            throw SiteCapabilityProblem("Interpolated entryPath '\(output)' is not a valid relative path.")
        }
        return output
    }

    private nonisolated static func scalarString(from value: JSONValue) -> String? {
        switch value {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d) where d.isFinite: return String(d)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    private nonisolated static func encodePathSegment(_ raw: String) -> String {
        if raw == "." { return "%2E" }
        if raw == ".." { return "%2E%2E" }
        return raw.addingPercentEncoding(withAllowedCharacters: unreservedPathCharacters) ?? ""
    }

    private nonisolated static func isSafeSameOriginRelativePath(_ path: String) -> Bool {
        guard path.utf8.count <= 2048,
              CapabilityManifest.isSafeRelativePathTemplate(path)
        else {
            return false
        }
        return true
    }

    private nonisolated static func normalizedOriginOrRaw(_ rawOrigin: String) -> String {
        if let url = URL(string: rawOrigin),
           let normalized = try? LearnedWorkflow.origin(of: url)
        {
            return normalized
        }
        return rawOrigin.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func originMatchesDomain(_ origin: String, filter: String) -> Bool {
        guard let host = URL(string: origin)?.host?.lowercased() else {
            return false
        }
        return host == filter || host.hasSuffix("." + filter)
    }

    fileprivate nonisolated static func normalizeHandle(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") {
            trimmed.removeFirst()
        }
        return trimmed.lowercased()
    }

    private nonisolated static func matchesExpectedSubject(
        expected: String,
        subject: String?,
        handle: String?
    ) -> Bool {
        let trimmedExpected = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExpected.isEmpty else { return false }

        if let subject = subject?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subject.isEmpty,
           trimmedExpected == subject
        {
            return true
        }
        let normalizedExpected = normalizeHandle(trimmedExpected)
        guard !normalizedExpected.isEmpty else { return false }

        if let handle = handle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !handle.isEmpty,
           normalizeHandle(handle) == normalizedExpected
        {
            return true
        }
        return false
    }

    private nonisolated static func resolveWriteSubject(from snapshot: ViewerSubjectSnapshot) -> String? {
        if let subject = snapshot.subject?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValidEngramIdentifier(subject)
        {
            return subject
        }
        if let handle = snapshot.handle?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let normalized = normalizeHandle(handle)
            if isValidEngramIdentifier(normalized) {
                return normalized
            }
        }
        return nil
    }

    private nonisolated static func isValidEngramIdentifier(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 255 && text.utf8.allSatisfy { (33...126).contains($0) }
    }

    private nonisolated static func makeLiveWriteScope(
        profile: String,
        origin: String,
        subject: String,
        capability: String,
        revision: String
    ) throws -> EngramWriteScope {
        do {
            return try EngramWriteScope(
                profile: profile,
                origin: origin,
                subject: subject,
                capability: capability,
                revision: revision
            )
        } catch {
            throw SiteCapabilityProblem("Observed live viewer scope is invalid.")
        }
    }

    private nonisolated static func clampedCreatedMs(_ nowMs: UInt64) -> Int64 {
        let ceiling = UInt64(Int64.max) - writePlanTTLMs
        return Int64(min(nowMs, ceiling))
    }

    private nonisolated static func formatWriteSummary(
        manifest: CapabilityManifest,
        profile: String,
        origin: String,
        subjectDisplay: String,
        params: [String: JSONValue],
        attachments: [CapabilityAttachmentDigest] = [],
        preflightDetail: String? = nil
    ) -> String {
        let scrubbedParams = scrubSecrets(.object(params))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let paramsText = (try? encoder.encode(scrubbedParams))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let clippedParams = ToolOutputCap.utf8SafePrefix(paramsText, maxBytes: 512)
        var parts: [String] = [
            "\(manifest.id.rawValue) on \(origin) as \(subjectDisplay) (profile '\(profile)'): \(clippedParams)"
        ]
        if let preflightDetail, !preflightDetail.isEmpty {
            let scrubbedDetail = scrubSecrets(.string(preflightDetail)).stringValue ?? preflightDetail
            parts.append(scrubbedDetail)
        }
        if !attachments.isEmpty {
            let attList = attachments.map { item in
                let prefix = String(item.sha256.prefix(12))
                return "\(item.filename) (\(item.mimeType), \(item.byteLength)B, sha256:\(prefix))"
            }.joined(separator: ", ")
            parts.append("attachments: [\(attList)]")
        }
        return parts.joined(separator: " | ")
    }

    /// New regression cases must exercise inputs that the live read can receive.
    nonisolated static func validateRepairFixture(_ fixture: CapabilityFixture, for manifest: CapabilityManifest) throws {
        let rungs = manifest.supportedRungs
        let supported = switch fixture.mode {
        case "project_dom": rungs.contains(.uiMacro)
        case "project_network": rungs.contains(.networkTap) || rungs.contains(.warmFetch)
        default: false
        }
        guard supported, !fixture.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SiteCapabilityProblem("Add a named project_dom or project_network fixture for a read that uses that mode.")
        }
        let resolved = try resolveParameters(manifest: manifest, supplied: fixture.params)
        guard resolved == mergedFixtureParameters(manifest: manifest, supplied: fixture.params) else {
            throw SiteCapabilityProblem("Use the parameter values the projector receives after normalization.")
        }
    }

    private nonisolated static func verifyFixtureOutput(
        mode: String,
        actual: JSONValue,
        expectedOutput: JSONValue,
        expectedInspectedCount: Int?
    ) -> (passed: Bool, detail: String?) {
        if let expectedCount = expectedInspectedCount,
           actual["inspectedCount"]?.intValue != Int64(expectedCount) {
            let got = actual["inspectedCount"]?.intValue.map(String.init) ?? "nil"
            return (false, "Expected inspectedCount \(expectedCount), got \(got).")
        }

        switch mode {
        case "project_network", "project_dom":
            if expectedOutput["ok"]?.boolValue == false {
                guard actual == expectedOutput else {
                    return (false, "Negative projection fixture output did not match expectedOutput.")
                }
            } else {
                guard let projection = extractProjection(from: actual) else {
                    return (false, "Return a successful projection with an output field and a valid inspectedCount.")
                }
                guard actual == expectedOutput || projection.output == expectedOutput else {
                    return (false, "Projected output did not match fixture expectedOutput.")
                }
            }
            return (true, nil)

        case "build_fetch", "verify_preflight", "verify_readback":
            if actual == expectedOutput { return (true, nil) }
            if actual["ok"]?.boolValue == true {
                if let nestedOutput = actual["output"], nestedOutput == expectedOutput {
                    return (true, nil)
                }
                if var withoutOk = actual.objectValue {
                    withoutOk.removeValue(forKey: "ok")
                    if .object(withoutOk) == expectedOutput {
                        return (true, nil)
                    }
                }
            }
            return (false, "Transform result did not match fixture expectedOutput.")

        default:
            return (false, "Unsupported fixture mode '\(mode)'.")
        }
    }

    private nonisolated static func extractProjection(
        from value: JSONValue
    ) -> (inspectedCount: Int, output: JSONValue)? {
        guard let object = value.objectValue,
              object["ok"]?.boolValue == true,
              let output = object["output"]
        else {
            return nil
        }
        let inspected: Int
        if let rawCount = object["inspectedCount"] {
            guard let parsed = rawCount.intValue, parsed >= 0 else { return nil }
            inspected = Int(parsed)
        } else {
            inspected = inferredInspectedCount(from: output)
        }
        return (inspected, output)
    }

    private nonisolated static func inferredInspectedCount(from value: JSONValue) -> Int {
        if let explicit = value["inspectedCount"]?.intValue, explicit >= 0 {
            return Int(explicit)
        }
        if let items = value.arrayValue {
            return items.count
        }
        if let items = value["items"]?.arrayValue {
            return items.count
        }
        return 1
    }

    private nonisolated static func parseWarmFetchDescriptor(
        _ value: JSONValue,
        defaultCookieMirrors: [Rung1CookieMirror],
        allowedOrigins: Set<String>
    ) -> WarmFetchRequest? {
        guard let top = value.objectValue else { return nil }
        if top["ok"]?.boolValue == false { return nil }
        guard top["ok"]?.boolValue == true || top["path"]?.stringValue != nil else {
            return nil
        }

        let container: [String: JSONValue]
        if top["path"]?.stringValue != nil {
            container = top
        } else if let nested = top["output"]?.objectValue, nested["path"]?.stringValue != nil {
            container = nested
        } else if let nested = top["request"]?.objectValue, nested["path"]?.stringValue != nil {
            container = nested
        } else {
            return nil
        }

        guard let path = container["path"]?.stringValue,
              isSafeSameOriginRelativePath(path)
        else {
            return nil
        }

        var origin: String? = nil
        if let rawOrigin = container["origin"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawOrigin.isEmpty
        {
            guard let parsedURL = URL(string: rawOrigin),
                  let normalized = try? LearnedWorkflow.origin(of: parsedURL),
                  allowedOrigins.contains(normalized)
            else {
                return nil
            }
            origin = normalized
        }

        let method = (container["method"]?.stringValue ?? "GET")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard !method.isEmpty else { return nil }

        var headers: [String: String] = [:]
        if let rawHeaders = container["headers"]?.objectValue {
            for (key, headerValue) in rawHeaders {
                if let text = headerValue.stringValue {
                    headers[key] = text
                }
            }
        }

        let body: String?
        if let rawBody = container["body"] {
            switch rawBody {
            case .null:
                body = nil
            case .string(let text):
                body = text
            default:
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                body = (try? encoder.encode(rawBody)).map { String(decoding: $0, as: UTF8.self) }
            }
        } else {
            body = nil
        }

        // Restrict cookieMirrors strictly to entries pre-declared in the validated manifest.
        var cookieMirrors = defaultCookieMirrors
        if let rawMirrors = container["cookieMirrors"]?.arrayValue, !defaultCookieMirrors.isEmpty {
            let allowedMirrors = Set(defaultCookieMirrors)
            let parsedMirrors = rawMirrors.compactMap { entry -> Rung1CookieMirror? in
                guard let obj = entry.objectValue,
                      let cookieName = obj["cookieName"]?.stringValue,
                      let headerName = obj["headerName"]?.stringValue
                else {
                    return nil
                }
                let mirror = Rung1CookieMirror(
                    cookieName: cookieName,
                    headerName: headerName,
                    stripQuotes: obj["stripQuotes"]?.boolValue ?? false
                )
                return allowedMirrors.contains(mirror) ? mirror : nil
            }
            if !parsedMirrors.isEmpty {
                cookieMirrors = parsedMirrors
            }
        }

        return WarmFetchRequest(
            origin: origin,
            path: path,
            method: method,
            headers: headers,
            cookieMirrors: cookieMirrors,
            body: body
        )
    }

    private nonisolated static func buildReadbackPayload(
        rung: CapabilityRung,
        fetchPayload: JSONValue?,
        domPayload: JSONValue?,
        macroPayload: JSONValue?
    ) -> JSONValue {
        var fields: [String: JSONValue] = [
            "rung": .string(rung.rawValue),
            "fetch": fetchPayload ?? .null,
            "response": fetchPayload ?? .null,
            "dispatchResponse": fetchPayload ?? macroPayload ?? .null,
            "dom": domPayload ?? macroPayload ?? .null,
            "domReadback": domPayload ?? macroPayload ?? .null,
            "readbackDom": domPayload ?? .null,
            "macro": macroPayload ?? .null,
        ]
        if let fetchObject = fetchPayload?.objectValue {
            if let status = fetchObject["status"] {
                fields["status"] = status
            }
            if let body = fetchObject["body"] {
                fields["body"] = body
            }
        }
        if let domObject = (domPayload ?? macroPayload)?.objectValue {
            for (key, value) in domObject where fields[key] == nil {
                fields[key] = value
            }
        }
        return .object(fields)
    }

    private nonisolated static func parseReadbackVerification(
        _ value: JSONValue
    ) -> (evidence: EngramReadback, output: JSONValue?) {
        var statusCandidate: String? = value.stringValue
        if statusCandidate == nil, let dict = value.objectValue {
            for key in ["status", "evidence", "readback", "outcome"] {
                if let str = dict[key]?.stringValue {
                    statusCandidate = str
                    break
                }
            }
            if statusCandidate == nil, let nested = dict["output"]?.objectValue {
                for key in ["status", "evidence", "readback", "outcome"] {
                    if let str = nested[key]?.stringValue {
                        statusCandidate = str
                        break
                    }
                }
            }
        }

        let normalized = statusCandidate?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        let evidence: EngramReadback
        switch normalized {
        case "applied":
            if value["ok"]?.boolValue == false {
                evidence = .unknown
            } else {
                evidence = .applied
            }
        case "absent", "definitively_absent", "definitivelyabsent":
            evidence = .definitivelyAbsent
        default:
            evidence = .unknown
        }

        let output: JSONValue? = value["output"] ?? (value.objectValue != nil ? value : nil)
        // Codable decodes a top-level null in the optional receipt field as nil on replay.
        return (evidence, output == .null ? nil : output)
    }
}

// MARK: - Durable SQLite WAL Receipt & EngramLedger Storage

struct WritePreflightOutcome: Codable, Equatable, Sendable {
    let resolved: [String: JSONValue]?
    let summaryDetail: String?
}

struct StoredCapabilityWriteRecord: Sendable {
    let capabilityId: CapabilityId
    let plan: EngramWritePlan
    let ledgerPhase: EngramWritePhase
    let params: [String: JSONValue]
    let attachmentDigests: [CapabilityAttachmentDigest]
    let preflightOutcome: WritePreflightOutcome?
    let summary: String
    let receipt: CapabilityReceipt
}

/// A write can read its journal at review and again just before dispatch.
/// Keep one verified result per connection. Compare the full SQLite value
/// even inside a transaction, since another process can replace it between
/// calls and rollback can restore an older checkpoint.
struct WriteLedgerReader {
    private var last: (bytes: Data, ledger: EngramLedger)?

    mutating func restore(_ bytes: Data?) throws -> EngramLedger {
        if let bytes, let last, bytes == last.bytes { return last.ledger }
        last = nil
        guard let bytes else { return EngramLedger() }
        guard let checkpoint = Data(base64Encoded: bytes) else {
            throw SiteCapabilityProblem("Stored Engram write ledger checkpoint is unreadable.")
        }
        let ledger: EngramLedger
        do {
            ledger = try EngramLedger(restoring: checkpoint)
        } catch {
            throw SiteCapabilityProblem("Stored Engram write ledger checkpoint failed verification.")
        }
        // Larger journals still load. Limit how much the connection keeps between reads.
        if bytes.count <= 4 * 1024 * 1024 { last = (bytes, ledger) }
        return ledger
    }
}

extension BrowserHistoryStore {
    private static let ledgerCheckpointKey = "__engram_ledger_checkpoint__"
    private static let receiptRetentionWindowMs: Int64 = 31 * 86_400_000
    private static let maxStoredCapabilityReceipts: Int64 = 8192

    private static func decodeCapabilityReceipt(_ json: String) throws -> CapabilityReceipt {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CapabilityReceipt.self, from: data)
        else {
            throw SiteCapabilityProblem("Stored site capability receipt is unreadable.")
        }
        return decoded
    }

    private static func encodeCapabilityReceipt(_ receipt: CapabilityReceipt) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(receipt)
        return String(decoding: data, as: UTF8.self)
    }

    private static func loadReceiptRow(
        _ db: HistorySQLite,
        key: String,
        expectedSignature: String
    ) throws -> CapabilityReceipt? {
        try db.rows(
            "SELECT signature, receipt_json FROM site_capability_receipts WHERE key=?",
            [.text(key)]
        ) { row in
            let storedSignature = row.string(0)
            guard storedSignature == expectedSignature else {
                throw SiteCapabilityProblem(
                    "Receipt key is already bound to a different capability request."
                )
            }
            return try decodeCapabilityReceipt(row.string(1))
        }.first
    }

    private static func pruneExpiredCapabilityReceipts(_ db: HistorySQLite, nowMs: Int64) throws {
        try db.run(
            """
            DELETE FROM site_capability_receipts
            WHERE created < ?
              AND key != ?
              AND key NOT IN (
                  SELECT receipt_key FROM site_capability_writes
                  WHERE phase IN ('prepared', 'approved', 'dispatched', 'indeterminate')
              )
            """,
            [.int(nowMs - receiptRetentionWindowMs), .text(ledgerCheckpointKey)]
        )
        let activeCount = try db.rows(
            "SELECT count(*) FROM site_capability_receipts WHERE key != ?",
            [.text(ledgerCheckpointKey)]
        ) { $0.number(0) }.first ?? 0
        guard activeCount < maxStoredCapabilityReceipts else {
            throw SiteCapabilityProblem("Site capability receipt capacity reached.")
        }
    }

    static func loadEngramLedger(_ db: HistorySQLite) throws -> EngramLedger {
        let rawCheckpoint = try db.rows(
            "SELECT receipt_json FROM site_capability_receipts WHERE key=?",
            [.text(ledgerCheckpointKey)]
        ) { $0.data(0) }.first
        return try db.writeLedger.restore(rawCheckpoint)
    }

    private static func saveEngramLedger(
        _ ledger: EngramLedger,
        nowMs: Int64,
        in db: HistorySQLite
    ) throws {
        let base64 = try ledger.checkpoint().base64EncodedString()
        try db.run(
            """
            INSERT INTO site_capability_receipts(
                key, signature, capability, profile, origin, state, receipt_json, created
            ) VALUES(?, '__checkpoint__', '__ledger__', 'default', 'internal://engram', 'checkpoint', ?, ?)
            ON CONFLICT(key) DO UPDATE SET
                receipt_json = excluded.receipt_json,
                created = excluded.created
            """,
            [.text(ledgerCheckpointKey), .text(base64), .int(nowMs)]
        )
        // An approved or dispatched plan must go through crash recovery
        // on the next read. Never cache the mutable ledger being saved.
        db.writeLedger = WriteLedgerReader()
    }

    fileprivate func capabilityRecoveryRecord(key: String) throws -> (signature: String, receipt: CapabilityReceipt)? {
        try db().rows("SELECT signature, receipt_json FROM site_capability_receipts WHERE key=?", [.text(key)]) {
            ($0.string(0), try Self.decodeCapabilityReceipt($0.string(1)))
        }.first
    }

    func releaseUnstartedRead(key: String, signature: String) throws {
        try db().run(
            "DELETE FROM site_capability_receipts WHERE key=? AND signature=? AND state='running'",
            [.text(key), .text(signature)]
        )
    }

    func lookupCapabilityReceipt(
        key: String,
        signature: String
    ) throws -> CapabilityReceipt? {
        let db = try db()
        return try Self.loadReceiptRow(db, key: key, expectedSignature: signature)
    }

    func claimCapabilityRead(
        key: String,
        signature: String,
        capability: CapabilityId,
        revisionDigest: String,
        profile: String,
        origin: String,
        recover: Bool,
        nowMs: UInt64
    ) throws -> CapabilityReceipt? {
        let db = try db()
        let timestamp = Int64(min(nowMs, UInt64(Int64.max)))
        return try db.transaction {
            if let existing = try Self.loadReceiptRow(db, key: key, expectedSignature: signature) {
                guard recover && existing.state == .running else {
                    return existing
                }
                let fenced = CapabilityReceipt(
                    key: existing.key,
                    capability: existing.capability,
                    revisionDigest: existing.revisionDigest,
                    profile: existing.profile,
                    origin: existing.origin,
                    subject: existing.subject,
                    handle: existing.handle,
                    state: .failed,
                    rungUsed: existing.rungUsed,
                    degradedFrom: existing.degradedFrom,
                    inspectedCount: existing.inspectedCount,
                    output: existing.output,
                    planId: existing.planId,
                    handoffId: existing.handoffId,
                    reason: "interrupted"
                )
                let encodedFenced = try Self.encodeCapabilityReceipt(fenced)
                try db.run(
                    "UPDATE site_capability_receipts SET state=?, receipt_json=? WHERE key=? AND signature=?",
                    [.text(CapabilityReceiptState.failed.rawValue), .text(encodedFenced), .text(key), .text(signature)]
                )
                return fenced
            }

            if recover {
                return CapabilityReceipt(
                    key: key,
                    capability: capability,
                    revisionDigest: revisionDigest,
                    profile: profile,
                    origin: origin,
                    state: .missing
                )
            }

            try Self.pruneExpiredCapabilityReceipts(db, nowMs: timestamp)
            let running = CapabilityReceipt(
                key: key,
                capability: capability,
                revisionDigest: revisionDigest,
                profile: profile,
                origin: origin,
                state: .running
            )
            let encoded = try Self.encodeCapabilityReceipt(running)
            try db.run(
                """
                INSERT INTO site_capability_receipts(
                    key, signature, capability, profile, origin, state, receipt_json, created
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(key),
                    .text(signature),
                    .text(capability.rawValue),
                    .text(profile),
                    .text(origin),
                    .text(CapabilityReceiptState.running.rawValue),
                    .text(encoded),
                    .int(timestamp),
                ]
            )
            return nil
        }
    }

    func finishCapabilityRead(
        _ receipt: CapabilityReceipt, signature: String, permit: CapabilityPermit, nowMs: UInt64
    ) throws -> CapabilityReceipt {
        try reserveStop(permit, outcome: .classify(receipt), retryAfterMs: receipt.retryAfterMs, nowMs: nowMs)
        let key = receipt.key
        let db = try db()
        let encoded = try Self.encodeCapabilityReceipt(receipt)
        return try db.transaction {
            try db.run(
                """
                UPDATE site_capability_receipts
                SET origin=?, state=?, receipt_json=?
                WHERE key=? AND signature=? AND state=?
                """,
                [
                    .text(receipt.origin),
                    .text(receipt.state.rawValue),
                    .text(encoded),
                    .text(key),
                    .text(signature),
                    .text(CapabilityReceiptState.running.rawValue),
                ]
            )
            guard let saved = try Self.loadReceiptRow(db, key: key, expectedSignature: signature) else {
                throw SiteCapabilityProblem("Capability read receipt disappeared before completion.")
            }
            return saved
        }
    }

    func saveStandaloneCapabilityReceipt(
        _ receipt: CapabilityReceipt,
        signature: String,
        nowMs: UInt64
    ) throws -> CapabilityReceipt {
        let db = try db()
        let timestamp = Int64(min(nowMs, UInt64(Int64.max)))
        let encoded = try Self.encodeCapabilityReceipt(receipt)
        return try db.transaction {
            if let existing = try Self.loadReceiptRow(db, key: receipt.key, expectedSignature: signature) {
                return existing
            }
            try Self.pruneExpiredCapabilityReceipts(db, nowMs: timestamp)
            try db.run(
                """
                INSERT INTO site_capability_receipts(
                    key, signature, capability, profile, origin, state, receipt_json, created
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(receipt.key),
                    .text(signature),
                    .text(receipt.capability.rawValue),
                    .text(receipt.profile),
                    .text(receipt.origin),
                    .text(receipt.state.rawValue),
                    .text(encoded),
                    .int(timestamp),
                ]
            )
            return receipt
        }
    }

    func prepareCapabilityWrite(
        plan: EngramWritePlan,
        receipt: CapabilityReceipt,
        signature: String,
        params: [String: JSONValue],
        attachmentDigests: [CapabilityAttachmentDigest] = [],
        preflightOutcome: WritePreflightOutcome? = nil,
        summary: String,
        createdMs: Int64,
        nowMs: UInt64
    ) throws -> CapabilityReceipt {
        let db = try db()
        let timestamp = Int64(min(nowMs, UInt64(Int64.max)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let paramsJSON = String(decoding: try encoder.encode(params), as: UTF8.self)
        let attachmentsJSON = String(decoding: try encoder.encode(attachmentDigests), as: UTF8.self)
        let preflightJSON: String
        if let preflightOutcome {
            preflightJSON = String(decoding: try encoder.encode(preflightOutcome), as: UTF8.self)
        } else {
            preflightJSON = ""
        }
        let receiptJSON = try Self.encodeCapabilityReceipt(receipt)

        return try db.transaction {
            if let existing = try Self.loadReceiptRow(db, key: receipt.key, expectedSignature: signature) {
                return existing
            }
            try Self.pruneExpiredCapabilityReceipts(db, nowMs: timestamp)
            var ledger = try Self.loadEngramLedger(db)
            do {
                try ledger.prepare(plan, now: nowMs)
            } catch {
                throw Self.mapLedgerError(error, planId: plan.id, scope: plan.scope, db: db)
            }
            try Self.saveEngramLedger(ledger, nowMs: timestamp, in: db)

            try db.run(
                """
                INSERT INTO site_capability_receipts(
                    key, signature, capability, profile, origin, state, receipt_json, created
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(receipt.key),
                    .text(signature),
                    .text(receipt.capability.rawValue),
                    .text(receipt.profile),
                    .text(receipt.origin),
                    .text(receipt.state.rawValue),
                    .text(receiptJSON),
                    .int(createdMs),
                ]
            )
            try db.run(
                """
                INSERT INTO site_capability_writes(
                    plan_id, receipt_key, capability, revision_digest, profile, origin, subject,
                    phase, params_json, attachments_json, preflight_json, summary, created, updated
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(plan.id.uuidString),
                    .text(receipt.key),
                    .text(plan.scope.capability),
                    .text(plan.scope.revision),
                    .text(plan.scope.profile),
                    .text(plan.scope.origin),
                    .text(plan.scope.subject),
                    .text(EngramWritePhase.prepared.rawValue),
                    .text(paramsJSON),
                    .text(attachmentsJSON),
                    .text(preflightJSON),
                    .text(summary),
                    .int(createdMs),
                    .int(timestamp),
                ]
            )
            return receipt
        }
    }

    func loadCapabilityWrite(planId: UUID, forDispatch: Bool = false) throws -> StoredCapabilityWriteRecord {
        let db = try db()
        return try db.transaction {
            let row = try db.rows(
                """
                SELECT w.receipt_key, w.capability, w.revision_digest, w.profile, w.origin,
                       w.subject, w.params_json, w.attachments_json, w.preflight_json, w.summary, w.created,
                       r.signature, r.receipt_json
                FROM site_capability_writes w
                JOIN site_capability_receipts r ON r.key = w.receipt_key
                WHERE w.plan_id = ?
                """,
                [.text(planId.uuidString)]
            ) { r in
                (
                    receiptKey: r.string(0),
                    capability: r.string(1),
                    revisionDigest: r.string(2),
                    profile: r.string(3),
                    origin: r.string(4),
                    subject: r.string(5),
                    paramsJSON: r.string(6),
                    attachmentsJSON: r.string(7),
                    preflightJSON: r.string(8),
                    summary: r.string(9),
                    created: r.number(10),
                    signature: r.string(11),
                    receiptJSON: r.string(12)
                )
            }.first

            guard let row else {
                throw SiteCapabilityProblem("Unknown write plan '\(planId.uuidString)'.")
            }

            let capabilityId = try CapabilityId(validating: row.capability)
            let scope: EngramWriteScope
            do {
                scope = try EngramWriteScope(
                    profile: row.profile,
                    origin: row.origin,
                    subject: row.subject,
                    capability: row.capability,
                    revision: row.revisionDigest
                )
            } catch {
                throw SiteCapabilityProblem("Stored write scope for '\(planId.uuidString)' is invalid.")
            }

            guard let paramsData = row.paramsJSON.data(using: .utf8),
                  let params = try? JSONDecoder().decode([String: JSONValue].self, from: paramsData)
            else {
                throw SiteCapabilityProblem("Stored write parameters for '\(planId.uuidString)' are unreadable.")
            }

            let attachmentDigests: [CapabilityAttachmentDigest]
            if let attData = row.attachmentsJSON.data(using: .utf8),
               let parsed = try? JSONDecoder().decode([CapabilityAttachmentDigest].self, from: attData)
            {
                attachmentDigests = parsed
            } else {
                throw SiteCapabilityProblem("Stored write attachments for '\(planId.uuidString)' are unreadable.")
            }

            let preflightOutcome: WritePreflightOutcome?
            if row.preflightJSON.isEmpty {
                preflightOutcome = nil
            } else if let pfData = row.preflightJSON.data(using: .utf8),
                      let parsed = try? JSONDecoder().decode(WritePreflightOutcome.self, from: pfData)
            {
                preflightOutcome = parsed
            } else {
                throw SiteCapabilityProblem("Stored write preflight state for '\(planId.uuidString)' is unreadable.")
            }

            let expiresAt = UInt64(max(0, row.created)) + SiteCapabilityStore.writePlanTTLMs
            let plan = EngramWritePlan(
                id: planId,
                scope: scope,
                requestDigest: row.signature,
                expiresAt: expiresAt
            )
            let ledger = try Self.loadEngramLedger(db)
            guard let ledgerPhase = ledger.phase(of: planId) else {
                throw SiteCapabilityProblem(
                    "Write plan '\(planId.uuidString)' is missing from the Engram write ledger."
                )
            }
            // Avoid contacting the provider or asking for approval for a blocked plan.
            // beginDispatch checks again in the transaction that records the write.
            if forDispatch, ledgerPhase == .prepared, ledger.hasUnresolvedWrite(in: scope) {
                throw Self.mapLedgerError(EngramLedgerError.unresolvedWrite, planId: planId, scope: scope, db: db)
            }
            let receipt = try Self.decodeCapabilityReceipt(row.receiptJSON)
            if forDispatch, ledgerPhase == .prepared {
                try Self.refusePendingViewerWrite(in: db, scope: scope, handle: receipt.handle)
            }

            return StoredCapabilityWriteRecord(
                capabilityId: capabilityId,
                plan: plan,
                ledgerPhase: ledgerPhase,
                params: params,
                attachmentDigests: attachmentDigests,
                preflightOutcome: preflightOutcome,
                summary: row.summary,
                receipt: receipt
            )
        }
    }

    func cancelCapabilityWrite(
        planId: UUID,
        reason: String,
        nowMs: UInt64
    ) throws -> CapabilityReceipt {
        let db = try db()
        let timestamp = Int64(min(nowMs, UInt64(Int64.max)))
        return try db.transaction {
            let existingRow = try db.rows(
                """
                SELECT w.receipt_key, w.origin, w.subject, w.capability, w.profile, w.revision_digest, r.receipt_json
                FROM site_capability_writes w
                JOIN site_capability_receipts r ON r.key = w.receipt_key
                WHERE w.plan_id = ?
                """,
                [.text(planId.uuidString)]
            ) { r in
                (
                    receiptKey: r.string(0),
                    origin: r.string(1),
                    subject: r.string(2),
                    capability: r.string(3),
                    profile: r.string(4),
                    revision: r.string(5),
                    receiptJSON: r.string(6)
                )
            }.first

            guard let existingRow else {
                throw SiteCapabilityProblem("Unknown write plan '\(planId.uuidString)'.")
            }

            var ledger = try Self.loadEngramLedger(db)
            do {
                try ledger.cancel(id: planId)
            } catch {
                let maybeScope = try? EngramWriteScope(
                    profile: existingRow.profile,
                    origin: existingRow.origin,
                    subject: existingRow.subject,
                    capability: existingRow.capability,
                    revision: existingRow.revision
                )
                throw Self.mapLedgerError(error, planId: planId, scope: maybeScope, db: db)
            }

            try Self.saveEngramLedger(ledger, nowMs: timestamp, in: db)
            let priorReceipt = try Self.decodeCapabilityReceipt(existingRow.receiptJSON)
            let cancelledReceipt = CapabilityReceipt(
                key: priorReceipt.key,
                capability: priorReceipt.capability,
                revisionDigest: priorReceipt.revisionDigest,
                profile: priorReceipt.profile,
                origin: priorReceipt.origin,
                subject: priorReceipt.subject,
                handle: priorReceipt.handle,
                state: .cancelled,
                rungUsed: nil,
                degradedFrom: [],
                inspectedCount: 0,
                output: nil,
                planId: planId.uuidString,
                reason: reason,
                attachments: priorReceipt.attachments
            )
            let encodedReceipt = try Self.encodeCapabilityReceipt(cancelledReceipt)

            try db.run(
                "UPDATE site_capability_writes SET phase=?, updated=? WHERE plan_id=?",
                [.text(EngramWritePhase.cancelled.rawValue), .int(timestamp), .text(planId.uuidString)]
            )
            try db.run(
                "UPDATE site_capability_receipts SET state=?, receipt_json=? WHERE key=?",
                [
                    .text(CapabilityReceiptState.cancelled.rawValue),
                    .text(encodedReceipt),
                    .text(existingRow.receiptKey),
                ]
            )
            return cancelledReceipt
        }
    }

    /// A different sign-in can change the cookie-derived subject. A matching
    /// verified handle may only block a duplicate. It never authorizes a write
    /// or releases a pending one in place of the original subject.
    private static func refusePendingViewerWrite(
        in db: HistorySQLite, scope: EngramWriteScope, handle: String?
    ) throws {
        let viewer = SiteCapabilityStore.normalizeHandle(handle ?? "")
        guard !viewer.isEmpty else { return }
        let blocked = try db.rows("""
            SELECT w.plan_id, r.receipt_json
            FROM site_capability_writes w JOIN site_capability_receipts r ON r.key=w.receipt_key
            WHERE w.origin=? AND w.capability=? AND w.subject<>? AND w.phase IN ('dispatched','indeterminate')
            """, [.text(scope.origin), .text(scope.capability), .text(scope.subject)]) { row -> String? in
                let receipt = try Self.decodeCapabilityReceipt(row.string(1))
                return SiteCapabilityStore.normalizeHandle(receipt.handle ?? "") == viewer ? row.string(0) : nil
            }
        if let id = blocked.compactMap({ $0 }).first {
            throw SiteCapabilityProblem("The same viewer has a pending write. Reconcile plan '\(id)' in its original profile.")
        }
    }

    func beginCapabilityWriteDispatch(
        plan: EngramWritePlan,
        liveScope: EngramWriteScope,
        preDispatchReceipt: CapabilityReceipt,
        nowMs: UInt64
    ) throws {
        let db = try db()
        let timestamp = Int64(min(nowMs, UInt64(Int64.max)))
        let encodedReceipt = try Self.encodeCapabilityReceipt(preDispatchReceipt)

        try db.transaction {
            try Self.refusePendingViewerWrite(in: db, scope: liveScope, handle: preDispatchReceipt.handle)
            var ledger = try Self.loadEngramLedger(db)
            do {
                try ledger.approve(plan, now: nowMs)
                try ledger.beginDispatch(
                    id: plan.id,
                    liveScope: liveScope,
                    requestDigest: plan.requestDigest,
                    now: nowMs
                )
            } catch {
                throw Self.mapLedgerError(error, planId: plan.id, scope: liveScope, db: db)
            }

            try Self.saveEngramLedger(ledger, nowMs: timestamp, in: db)
            try db.run(
                "UPDATE site_capability_writes SET phase=?, updated=? WHERE plan_id=?",
                [.text(EngramWritePhase.dispatched.rawValue), .int(timestamp), .text(plan.id.uuidString)]
            )
            try db.run(
                "UPDATE site_capability_receipts SET origin=?, state=?, receipt_json=? WHERE key=?",
                [
                    .text(preDispatchReceipt.origin),
                    .text(preDispatchReceipt.state.rawValue),
                    .text(encodedReceipt),
                    .text(preDispatchReceipt.key),
                ]
            )
        }
    }

    func reconcileCapabilityWrite(
        permit: CapabilityPermit,
        plan: EngramWritePlan,
        liveScope: EngramWriteScope,
        evidence: EngramReadback,
        receipt: CapabilityReceipt,
        nowMs: UInt64
    ) throws -> CapabilityReceipt {
        try reserveStop(permit, outcome: .classify(receipt), retryAfterMs: receipt.retryAfterMs, nowMs: nowMs)
        let db = try db()
        let timestamp = Int64(min(nowMs, UInt64(Int64.max)))
        let encodedReceipt = try Self.encodeCapabilityReceipt(receipt)

        return try db.transaction {
            var ledger = try Self.loadEngramLedger(db)
            do {
                try ledger.reconcile(plan, liveScope: liveScope, evidence: evidence)
            } catch {
                throw Self.mapLedgerError(error, planId: plan.id, scope: liveScope, db: db)
            }

            let nextPhase = ledger.phase(of: plan.id) ?? .indeterminate
            try Self.saveEngramLedger(ledger, nowMs: timestamp, in: db)
            try db.run(
                "UPDATE site_capability_writes SET phase=?, updated=? WHERE plan_id=?",
                [.text(nextPhase.rawValue), .int(timestamp), .text(plan.id.uuidString)]
            )
            try db.run(
                "UPDATE site_capability_receipts SET origin=?, state=?, receipt_json=? WHERE key=?",
                [
                    .text(receipt.origin),
                    .text(receipt.state.rawValue),
                    .text(encodedReceipt),
                    .text(receipt.key),
                ]
            )
            return receipt
        }
    }

    private static func mapLedgerError(
        _ error: any Error,
        planId: UUID,
        scope: EngramWriteScope?,
        db: HistorySQLite
    ) -> SiteCapabilityProblem {
        guard let ledgerError = error as? EngramLedgerError else {
            return SiteCapabilityProblem(error.localizedDescription)
        }
        switch ledgerError {
        case .unresolvedWrite:
            if let scope {
                let blockingPlan = (try? db.rows(
                    """
                    SELECT plan_id FROM site_capability_writes
                    WHERE origin=? AND subject=? AND capability=?
                      AND phase IN ('dispatched', 'indeterminate')
                    ORDER BY updated DESC LIMIT 1
                    """,
                    [.text(scope.origin), .text(scope.subject), .text(scope.capability)]
                ) { $0.string(0) }.first) ?? nil
                let suffix = blockingPlan.map { " Reconcile unsettled plan '\($0)' first." } ?? ""
                return SiteCapabilityProblem(
                    "Unsettled write fence active on (\(scope.origin), \(scope.subject), \(scope.capability)).\(suffix)"
                )
            }
            return SiteCapabilityProblem("Another unsettled write fence blocks plan '\(planId.uuidString)'.")
        case .expired:
            return SiteCapabilityProblem("Write plan '\(planId.uuidString)' has expired.")
        case .planMismatch:
            return SiteCapabilityProblem(
                "Live viewer scope or request digest does not match write plan '\(planId.uuidString)' (subject_mismatch)."
            )
        case .wrongPhase:
            return SiteCapabilityProblem(
                "Write plan '\(planId.uuidString)' is not in a valid phase for this transition."
            )
        case .unknownPlan:
            return SiteCapabilityProblem("Unknown write plan '\(planId.uuidString)'.")
        case .duplicatePlan:
            return SiteCapabilityProblem("Duplicate write plan '\(planId.uuidString)'.")
        case .invalidScope:
            return SiteCapabilityProblem("Invalid write scope for plan '\(planId.uuidString)'.")
        case .invalidRequestDigest:
            return SiteCapabilityProblem("Invalid request digest for plan '\(planId.uuidString)'.")
        case .invalidCheckpoint:
            return SiteCapabilityProblem("Stored Engram write ledger checkpoint is invalid.")
        }
    }
}
