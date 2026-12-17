// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Compiles a secret-scrubbed `CapabilityCaptureSnapshot` (from `vapor-browser op capture` or
/// `vapor-browser teach --capture-network`) into a portable, offline-graded 3-file site capability
/// package (`manifest.json`, `project.js`, `fixtures.json`).
public enum SiteCapabilityCompiler {
    /// Scrubs sensitive query parameters, credentials, keys, Bearer tokens, and JWTs from a captured
    /// network exchange before it leaves the daemon or enters any fixture file.
    public static func scrub(exchange: NetworkTapExchange) -> NetworkTapExchange? {
        guard let rawData = exchange.responseBody.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: rawData)
        else {
            return nil
        }
        let scrubbedBody = SiteCapabilityStore.scrubSecrets(decoded)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let encodedBody = try? encoder.encode(scrubbedBody),
              encodedBody.count <= NetworkTapExchange.maxBodyBytes
        else {
            return nil
        }
        return NetworkTapExchange(
            sequence: exchange.sequence,
            timestampMs: exchange.timestampMs,
            url: SiteCapabilityStore.scrubURL(exchange.url),
            method: exchange.method.uppercased(),
            status: exchange.status,
            mimeType: exchange.mimeType,
            responseBody: String(decoding: encodedBody, as: UTF8.self)
        )
    }

    /// Recursively scrubs every exchange and URL in a capture snapshot.
    public static func scrub(snapshot: CapabilityCaptureSnapshot) -> CapabilityCaptureSnapshot {
        let scrubbedExchanges = snapshot.exchanges.compactMap(Self.scrub(exchange:))
        var apiOrigins: [String] = []
        var seenOrigins: Set<String> = [snapshot.origin]
        for origin in snapshot.allowedApiOrigins {
            if let parsed = URL(string: origin),
               let normalized = try? LearnedWorkflow.origin(of: parsed),
               seenOrigins.insert(normalized).inserted
            {
                apiOrigins.append(normalized)
            }
        }
        for exchange in scrubbedExchanges {
            if let url = URL(string: exchange.url),
               let exOrigin = try? LearnedWorkflow.origin(of: url),
               seenOrigins.insert(exOrigin).inserted
            {
                apiOrigins.append(exOrigin)
            }
        }
        return CapabilityCaptureSnapshot(
            status: snapshot.status,
            capability: snapshot.capability,
            profile: snapshot.profile,
            origin: snapshot.origin,
            path: sanitizeRelativePath(snapshot.path),
            title: snapshot.title,
            allowedApiOrigins: Array(apiOrigins.prefix(8)),
            exchanges: scrubbedExchanges,
            domHint: snapshot.domHint
        )
    }

    /// Compiles a scrubbed capture snapshot into a validated, offline-graded `CapabilityPackage`.
    public static func compile(
        snapshot rawSnapshot: CapabilityCaptureSnapshot,
        transformEvaluator: (@Sendable (String, JSONValue) throws -> JSONValue)? = nil
    ) throws -> (package: CapabilityPackage, report: CapabilityGradeReport) {
        let snapshot = scrub(snapshot: rawSnapshot)
        guard let originURL = URL(string: snapshot.origin),
              let normalizedOrigin = try? LearnedWorkflow.origin(of: originURL)
        else {
            throw SiteCapabilityProblem("Captured page origin '\(snapshot.origin)' is not a valid HTTP or HTTPS origin.")
        }

        let candidates = rankCandidateExchanges(snapshot.exchanges)
        let primary = candidates.first
        let tapSubstrings = deriveTapSubstrings(from: candidates)
        let graphqlOp = candidates.compactMap { detectGraphQLOperation(from: $0.exchange.url) }.first

        let hasNetwork = primary != nil && !tapSubstrings.isEmpty
        let hasTableDom = snapshot.domHint.hasTables && !snapshot.domHint.tableHeaders.isEmpty
        let hasArticleDom = snapshot.domHint.articleCount > 0 && !(snapshot.domHint.articleSelector?.isEmpty ?? true)
        guard hasNetwork || hasTableDom || hasArticleDom else {
            throw SiteCapabilityProblem(
                "No JSON API responses or structured tables/articles were captured on '\(normalizedOrigin)'. Navigate or scroll to load data, then capture again."
            )
        }

        let rung1: Rung1Spec?
        if hasNetwork {
            let safeApiOrigins = snapshot.allowedApiOrigins.filter { origin in
                if normalizedOrigin.hasPrefix("https://") && !origin.hasPrefix("https://") {
                    return false
                }
                return origin != normalizedOrigin
            }
            rung1 = Rung1Spec(
                tapUrlSubstrings: tapSubstrings,
                allowedApiOrigins: Array(safeApiOrigins.prefix(8)),
                graphqlOperationName: graphqlOp,
                graphqlBundleGlobals: Array(snapshot.domHint.webpackGlobals.prefix(4)),
                warmFetchEnabled: false,
                tapScrollPages: 1,
                tapWaitMs: 4000
            )
        } else {
            rung1 = nil
        }

        let rung2Steps: [CapabilityUIStep]
        let rung2DomExtractorJS: String?
        if hasTableDom {
            rung2Steps = [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "table, [role='table'], [role='grid']"),
                    timeoutMs: 8000
                ),
            ]
            rung2DomExtractorJS = Self.genericTableDomExtractorJS
        } else if hasArticleDom, let selector = snapshot.domHint.articleSelector {
            rung2Steps = [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: selector),
                    timeoutMs: 8000
                ),
            ]
            rung2DomExtractorJS = Self.genericArticleDomExtractorJS(selector: selector)
        } else {
            rung2Steps = []
            rung2DomExtractorJS = nil
        }

        let summaryTitle = snapshot.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSummary = summaryTitle.isEmpty
            ? "Captured read capability for \(snapshot.capability.rawValue) on \(normalizedOrigin)."
            : "Captured read capability for \(summaryTitle) on \(normalizedOrigin)."
        let summary = ToolOutputCap.utf8SafePrefix(rawSummary, maxBytes: 240)

        let manifest = CapabilityManifest(
            id: snapshot.capability,
            summary: summary,
            allowedOrigins: [normalizedOrigin],
            entryPathTemplate: sanitizeRelativePath(snapshot.path),
            safety: .read,
            parameters: [
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of extracted items to return.",
                    defaultValue: .int(25)
                ),
            ],
            rung1: rung1,
            rung2Steps: rung2Steps,
            rung2DomExtractorJS: rung2DomExtractorJS
        )

        let moduleSource = generateModuleJS(
            capability: snapshot.capability,
            primary: primary,
            hasTableDom: hasTableDom,
            hasArticleDom: hasArticleDom
        )

        let evaluator: @Sendable (String, JSONValue) throws -> JSONValue = transformEvaluator ?? { mod, input in
            try EngramSandbox.transform(
                module: mod,
                input: input,
                maxInputBytes: EngramSandbox.maxInputJSONBytes
            )
        }

        let fixtures = try buildFixtures(
            capability: snapshot.capability,
            moduleSource: moduleSource,
            primary: primary,
            domHint: snapshot.domHint,
            hasTableDom: hasTableDom,
            hasArticleDom: hasArticleDom,
            evaluator: evaluator
        )

        let package = try CapabilityPackage(
            manifest: manifest,
            moduleSource: moduleSource,
            fixtures: fixtures,
            source: .userInstalled
        )
        let report = try SiteCapabilityStore.grade(package: package, transformEvaluator: evaluator)
        guard report.passed else {
            let failed = report.results.filter { !$0.passed }.map { "\($0.name): \($0.detail ?? "failed")" }.joined(separator: "; ")
            throw SiteCapabilityProblem("Scaffolded capability failed offline fixture grading (\(failed)).")
        }
        return (package, report)
    }

    /// Writes a compiled capability package (`manifest.json`, `project.js`, `fixtures.json`) on the CLI side.
    /// Never called by the daemon process.
    public static func writePackage(_ package: CapabilityPackage, toDirectory directoryPath: String) throws -> URL {
        let expanded = (directoryPath as NSString).expandingTildeInPath
        let dirURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        let fm = FileManager.default
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let values = try dirURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard values.isSymbolicLink != true else {
            throw SiteCapabilityProblem("Output directory '\(dirURL.path)' must not be a symbolic link.")
        }

        let manifestData = try editableJSON(package.manifest, maxBytes: CapabilityPackage.maxManifestBytes)
        let moduleData = Data(package.moduleSource.utf8)
        let fixturesData = try editableJSON(package.fixtures, maxBytes: CapabilityPackage.maxFixtureBytes)

        try writePrivateFile(manifestData, to: dirURL.appendingPathComponent("manifest.json"))
        try writePrivateFile(moduleData, to: dirURL.appendingPathComponent("project.js"))
        try writePrivateFile(fixturesData, to: dirURL.appendingPathComponent("fixtures.json"))
        return dirURL
    }

    /// Keep a working copy readable unless indentation would prevent reloading it.
    static func editableJSON<T: Encodable>(_ value: T, maxBytes: Int) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let formatted = try encoder.encode(value)
        if formatted.count <= maxBytes { return formatted }
        let compact = try CapabilityRepair.encode(value)
        guard compact.count <= maxBytes else {
            throw SiteCapabilityProblem("Reduce the package file to \(maxBytes) bytes or fewer.")
        }
        return compact
    }

    // MARK: - Candidate Discovery & Projection Synthesis

    private struct RankedCandidate {
        let exchange: NetworkTapExchange
        let decoded: JSONValue
        let unwrapOkTuple: Bool
        let arrayPath: [String]?
        let itemCount: Int
        let score: Int
    }

    private static func rankCandidateExchanges(_ exchanges: [NetworkTapExchange]) -> [RankedCandidate] {
        var ranked: [RankedCandidate] = []
        for exchange in exchanges {
            guard (200..<300).contains(exchange.status),
                  let data = exchange.responseBody.data(using: .utf8),
                  let json = try? JSONDecoder().decode(JSONValue.self, from: data)
            else {
                continue
            }

            let unwrapped: JSONValue
            let isOkTuple: Bool
            if case .array(let arr) = json, arr.count >= 2, arr[0] == .string("Ok") {
                unwrapped = arr[1]
                isOkTuple = true
            } else {
                unwrapped = json
                isOkTuple = false
            }

            let urlPenalty = boilerplatePenalty(for: exchange.url)
            if let bestArray = findBestObjectArrayPath(in: unwrapped, prefix: [], depth: 0) {
                let score = 100 + min(bestArray.count, 50) * 5 + bestArray.fieldRichness * 3 - urlPenalty
                ranked.append(
                    RankedCandidate(
                        exchange: exchange,
                        decoded: json,
                        unwrapOkTuple: isOkTuple,
                        arrayPath: bestArray.path,
                        itemCount: bestArray.count,
                        score: score
                    )
                )
            } else if case .object(let dict) = unwrapped, dict.count >= 2 {
                let score = 20 + min(dict.count, 20) - urlPenalty
                ranked.append(
                    RankedCandidate(
                        exchange: exchange,
                        decoded: json,
                        unwrapOkTuple: isOkTuple,
                        arrayPath: nil,
                        itemCount: 1,
                        score: score
                    )
                )
            }
        }
        return ranked.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.exchange.sequence > rhs.exchange.sequence
        }
    }

    private static func boilerplatePenalty(for rawURL: String) -> Int {
        let lower = rawURL.lowercased()
        let noiseNeedles = [
            "hashflags",
            "fleetline",
            "productsubscriptions",
            "grokaccountjwt",
            "datasavermode",
            "creatorstudiotabbar",
            "badge_count",
            "client_event",
            "/settings.json",
            "/actions/app-config",
            "getthirdpartytrackingpixels",
            "marknotificationsseen",
            "updatesearchhistoryrequest",
            "register.cooloff",
            "/litms/",
        ]
        if noiseNeedles.contains(where: { lower.contains($0) }) {
            return 250
        }
        return 0
    }

    private struct ArrayMatch {
        let path: [String]
        let count: Int
        let fieldRichness: Int
    }

    private static func findBestObjectArrayPath(
        in value: JSONValue,
        prefix: [String],
        depth: Int
    ) -> ArrayMatch? {
        guard depth <= 5 else { return nil }
        switch value {
        case .array(let items):
            let objectItems = items.compactMap(\.objectValue)
            if !objectItems.isEmpty {
                let richness = objectItems.prefix(5).map(\.count).max() ?? 0
                return ArrayMatch(path: prefix, count: objectItems.count, fieldRichness: richness)
            }
            return nil
        case .object(let dict):
            var best: ArrayMatch?
            for key in dict.keys.sorted() {
                guard let child = dict[key],
                      let candidate = findBestObjectArrayPath(in: child, prefix: prefix + [key], depth: depth + 1)
                else {
                    continue
                }
                if let existing = best {
                    let candRank = candidate.count * 4 + candidate.fieldRichness * 3 - candidate.path.count
                    let existRank = existing.count * 4 + existing.fieldRichness * 3 - existing.path.count
                    if candRank > existRank {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
            }
            return best
        default:
            return nil
        }
    }

    private static func deriveTapSubstrings(from candidates: [RankedCandidate]) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        for candidate in candidates.prefix(3) {
            guard let url = URL(string: candidate.exchange.url) else { continue }
            let rawSegments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            let stable = rawSegments.filter { !looksVolatilePathSegment($0) }
            let picked: String
            if stable.count >= 2 {
                picked = "/" + stable.suffix(2).joined(separator: "/")
            } else if let last = stable.last {
                picked = "/" + last
            } else if !url.path.isEmpty {
                picked = url.path
            } else {
                continue
            }
            if seen.insert(picked).inserted {
                out.append(picked)
            }
        }
        return out
    }

    private static func looksVolatilePathSegment(_ segment: String) -> Bool {
        if segment.allSatisfy(\.isNumber) { return true }
        if UUID(uuidString: segment) != nil { return true }
        if segment.count >= 18,
           segment.contains(where: { $0.isNumber }),
           segment.contains(where: { $0.isUppercase }),
           segment.contains(where: { $0.isLowercase })
        {
            return true
        }
        return false
    }

    private static func detectGraphQLOperation(from urlString: String) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        let comps = url.pathComponents
        if let idx = comps.firstIndex(where: { $0.lowercased() == "graphql" }) {
            if idx + 2 < comps.count {
                let op = comps[idx + 2]
                if !op.isEmpty && !looksVolatilePathSegment(op) {
                    return op
                }
            }
        }
        return nil
    }

    private static func sanitizeRelativePath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        let pathOnly = trimmed.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        let prefixed = pathOnly.hasPrefix("/") ? pathOnly : "/" + pathOnly
        return CapabilityManifest.isSafeRelativePathTemplate(prefixed) ? prefixed : "/"
    }

    private static func generateModuleJS(
        capability: CapabilityId,
        primary: RankedCandidate?,
        hasTableDom: Bool,
        hasArticleDom: Bool
    ) -> String {
        let pathLiteral: String
        let unwrapTupleLiteral: String
        let objectKeysLiteral: String
        if let primary {
            unwrapTupleLiteral = primary.unwrapOkTuple ? "true" : "false"
            if let arrPath = primary.arrayPath {
                let encoded = (try? JSONEncoder().encode(arrPath)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
                pathLiteral = encoded
                objectKeysLiteral = "null"
            } else {
                pathLiteral = "null"
                let unwrapped = primary.unwrapOkTuple
                    ? (primary.decoded.arrayValue?.dropFirst().first ?? primary.decoded)
                    : primary.decoded
                let keys = Array((unwrapped.objectValue?.keys.sorted() ?? []).prefix(8))
                objectKeysLiteral = (try? JSONEncoder().encode(keys)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
            }
        } else {
            unwrapTupleLiteral = "false"
            pathLiteral = "null"
            objectKeysLiteral = "null"
        }

        let domModeBlock: String
        if hasTableDom {
            domModeBlock = #"""
              if (envelope.mode === "project_dom") {
                const dom = envelope.payload;
                if (!dom || typeof dom !== "object" || dom.containerFound === false || !Array.isArray(dom.headers) || !Array.isArray(dom.rows)) {
                  return { ok: false, reason: "Missing structured table in DOM payload." };
                }
                const headers = dom.headers.map((h, i) => String(h || ("col_" + i)).trim() || ("col_" + i));
                const items = [];
                for (const row of dom.rows) {
                  if (!Array.isArray(row)) continue;
                  const entry = {};
                  for (let i = 0; i < headers.length && i < row.length; i += 1) {
                    entry[headers[i]] = row[i];
                  }
                  items.push(entry);
                }
                return {
                  ok: true,
                  inspectedCount: dom.rows.length,
                  output: { items: items.slice(0, maxItems) }
                };
              }
            """#
        } else if hasArticleDom {
            domModeBlock = #"""
              if (envelope.mode === "project_dom") {
                const dom = envelope.payload;
                if (!dom || typeof dom !== "object" || dom.containerFound === false || !Array.isArray(dom.items)) {
                  return { ok: false, reason: "Missing structured article items in DOM payload." };
                }
                return {
                  ok: true,
                  inspectedCount: dom.items.length,
                  output: { items: dom.items.slice(0, maxItems) }
                };
              }
            """#
        } else {
            domModeBlock = #"""
              if (envelope.mode === "project_dom") {
                return { ok: false, reason: "DOM fallback is not configured for this captured capability." };
              }
            """#
        }

        return """
        // Auto-scaffolded by `vapor-browser op capture` for \(capability.rawValue).
        // Edit this zero-I/O QuickJS projector and re-verify with `vapor-browser op test --dir <dir>`.
        const UNWRAP_OK_TUPLE = \(unwrapTupleLiteral);
        const ARRAY_PATH = \(pathLiteral);
        const EXPECTED_OBJECT_KEYS = \(objectKeysLiteral);

        function clampInt(value, fallback, minVal, maxVal) {
          if (typeof value === "number" && Number.isFinite(value)) {
            return Math.max(minVal, Math.min(maxVal, Math.trunc(value)));
          }
          return fallback;
        }

        function unwrapBodies(payload) {
          if (payload === null || typeof payload !== "object") return [];
          const list = Array.isArray(payload) ? payload : [payload];
          const out = [];
          for (const item of list) {
            if (!item || typeof item !== "object") continue;
            let body = null;
            if ("body" in item && ("url" in item || "status" in item || "sequence" in item)) {
              body = item.body;
            } else if (typeof item.responseBody === "string") {
              try { body = JSON.parse(item.responseBody); } catch (_) { body = null; }
            } else {
              body = item;
            }
            if (body !== null && body !== undefined && typeof body === "object") {
              if (UNWRAP_OK_TUPLE && Array.isArray(body) && body.length >= 2 && body[0] === "Ok") {
                out.push(body[1]);
              } else {
                out.push(body);
              }
            }
          }
          return out;
        }

        function hasOwn(obj, key) {
          return Object.prototype.hasOwnProperty.call(obj, key);
        }

        function walkPath(node, path) {
          let cur = node;
          for (const segment of path) {
            if (!cur || typeof cur !== "object" || !hasOwn(cur, segment)) return undefined;
            cur = cur[segment];
          }
          return cur;
        }

        function truncateCodepoints(str, maxChars) {
          const chars = Array.from(str);
          return chars.length > maxChars ? chars.slice(0, maxChars).join("") : str;
        }

        function compactValue(val, depth) {
          if (val === null || typeof val === "boolean" || typeof val === "number") return val;
          if (typeof val === "string") return val.length > 512 ? truncateCodepoints(val, 512) : val;
          if (depth >= 2) return null;
          if (Array.isArray(val)) {
            return val.slice(0, 12).map((item) => compactValue(item, depth + 1));
          }
          if (typeof val === "object") {
            const out = {};
            const keys = Object.keys(val).sort().slice(0, 16);
            for (const k of keys) {
              out[k] = compactValue(val[k], depth + 1);
            }
            return out;
          }
          return null;
        }

        export function transform(envelope) {
          if (!envelope || typeof envelope !== "object") {
            return { ok: false, reason: "Invalid transform envelope." };
          }
          const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
          const maxItems = clampInt(params.maxItems, 25, 1, 200);

          if (envelope.mode === "project_network") {
            const bodies = unwrapBodies(envelope.payload);
            if (Array.isArray(ARRAY_PATH)) {
              let foundContainer = false;
              let inspectedCount = 0;
              const items = [];
              for (const body of bodies) {
                const target = walkPath(body, ARRAY_PATH);
                if (!Array.isArray(target)) continue;
                foundContainer = true;
                for (const row of target) {
                  inspectedCount += 1;
                  items.push(compactValue(row, 0));
                }
              }
              if (!foundContainer) {
                return { ok: false, reason: "Expected JSON array container missing from network payload." };
              }
              return {
                ok: true,
                inspectedCount,
                output: { items: items.slice(0, maxItems) }
              };
            }

            if (Array.isArray(EXPECTED_OBJECT_KEYS) && EXPECTED_OBJECT_KEYS.length > 0) {
              const items = [];
              for (const body of bodies) {
                if (!body || typeof body !== "object" || Array.isArray(body)) continue;
                const matched = EXPECTED_OBJECT_KEYS.some((k) => hasOwn(body, k));
                if (!matched) continue;
                items.push(compactValue(body, 0));
              }
              if (items.length === 0) {
                return { ok: false, reason: "Expected JSON object fields missing from network payload." };
              }
              return {
                ok: true,
                inspectedCount: items.length,
                output: { items: items.slice(0, maxItems) }
              };
            }

            return { ok: false, reason: "Network projection is not configured for this capability." };
          }

        \(domModeBlock)

          return { ok: false, reason: "Unsupported transform mode." };
        }
        """
    }

    private static func buildFixtures(
        capability: CapabilityId,
        moduleSource: String,
        primary: RankedCandidate?,
        domHint: CapabilityCaptureDOMHint,
        hasTableDom: Bool,
        hasArticleDom: Bool,
        evaluator: @Sendable (String, JSONValue) throws -> JSONValue
    ) throws -> [CapabilityFixture] {
        var fixtures: [CapabilityFixture] = []

        if let primary {
            let positiveRawPayload: JSONValue = .array([
                .object([
                    "url": .string(primary.exchange.url),
                    "method": .string(primary.exchange.method),
                    "status": .int(Int64(primary.exchange.status)),
                    "body": primary.decoded,
                ]),
            ])
            let positiveResult = try evaluator(
                moduleSource,
                .object([
                    "mode": .string("project_network"),
                    "capability": .string(capability.rawValue),
                    "params": .object(["maxItems": .int(25)]),
                    "payload": positiveRawPayload,
                ])
            )
            guard positiveResult["ok"]?.boolValue == true,
                  let posOutput = positiveResult["output"],
                  let posCount = positiveResult["inspectedCount"]?.intValue
            else {
                throw SiteCapabilityProblem("Generated projector failed to project captured primary network exchange.")
            }
            fixtures.append(
                CapabilityFixture(
                    name: "captured_network_positive",
                    mode: "project_network",
                    params: ["maxItems": .int(25)],
                    rawPayload: positiveRawPayload,
                    expectedInspectedCount: Int(posCount),
                    expectedOutput: posOutput
                )
            )

            // Empty-match negative control when targeting an array container.
            if let arrayPath = primary.arrayPath {
                var emptyBody: JSONValue = .array([])
                for key in arrayPath.reversed() {
                    emptyBody = .object([key: emptyBody])
                }
                if primary.unwrapOkTuple {
                    emptyBody = .array([.string("Ok"), emptyBody])
                }
                let emptyRaw: JSONValue = .array([
                    .object([
                        "url": .string(primary.exchange.url),
                        "method": .string(primary.exchange.method),
                        "status": .int(200),
                        "body": emptyBody,
                    ]),
                ])
                fixtures.append(
                    CapabilityFixture(
                        name: "network_empty_control",
                        mode: "project_network",
                        params: ["maxItems": .int(25)],
                        rawPayload: emptyRaw,
                        expectedInspectedCount: 0,
                        expectedOutput: .object(["items": .array([])])
                    )
                )
            }

            // Schema-drift control verifying ReadOnlyBailout fires on broken upstream payloads.
            let driftPayload: JSONValue = .array([
                .object([
                    "url": .string(primary.exchange.url),
                    "method": .string(primary.exchange.method),
                    "status": .int(200),
                    "body": .object(["unexpectedSchemaDrift": .bool(true)]),
                ]),
            ])
            let driftActual = try evaluator(
                moduleSource,
                .object([
                    "mode": .string("project_network"),
                    "capability": .string(capability.rawValue),
                    "params": .object(["maxItems": .int(25)]),
                    "payload": driftPayload,
                ])
            )
            fixtures.append(
                CapabilityFixture(
                    name: "network_schema_drift_bailout",
                    mode: "project_network",
                    params: ["maxItems": .int(25)],
                    rawPayload: driftPayload,
                    expectedOutput: driftActual
                )
            )
        } else if hasTableDom {
            let headers = Array(domHint.tableHeaders.prefix(6))
            let sampleRow = headers.enumerated().map { idx, _ in JSONValue.string("sample_\(idx + 1)") }
            let domPayload: JSONValue = .object([
                "containerFound": .bool(true),
                "headers": .array(headers.map(JSONValue.string)),
                "rows": .array([.array(sampleRow)]),
            ])
            let domResult = try evaluator(
                moduleSource,
                .object([
                    "mode": .string("project_dom"),
                    "capability": .string(capability.rawValue),
                    "params": .object(["maxItems": .int(25)]),
                    "payload": domPayload,
                ])
            )
            guard domResult["ok"]?.boolValue == true, let domOutput = domResult["output"] else {
                throw SiteCapabilityProblem("Generated DOM projector failed on table sample.")
            }
            fixtures.append(
                CapabilityFixture(
                    name: "dom_table_sample",
                    mode: "project_dom",
                    params: ["maxItems": .int(25)],
                    rawPayload: domPayload,
                    expectedInspectedCount: 1,
                    expectedOutput: domOutput
                )
            )
        } else if hasArticleDom {
            let domPayload: JSONValue = .object([
                "containerFound": .bool(true),
                "items": .array([
                    .object(["text": .string("Sample captured article"), "href": .string("/item/1")]),
                ]),
            ])
            fixtures.append(
                CapabilityFixture(
                    name: "dom_article_sample",
                    mode: "project_dom",
                    params: ["maxItems": .int(25)],
                    rawPayload: domPayload,
                    expectedInspectedCount: 1,
                    expectedOutput: .object([
                        "items": .array([
                            .object(["text": .string("Sample captured article"), "href": .string("/item/1")]),
                        ]),
                    ])
                )
            )
        }

        return fixtures
    }

    private static func writePrivateFile(_ data: Data, to destination: URL) throws {
        let fm = FileManager.default
        let tempURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tempURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw SiteCapabilityProblem("Could not write '\(destination.path)'.")
        }
        do {
            if fm.fileExists(atPath: destination.path) {
                let attrs = try destination.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard attrs.isSymbolicLink != true else {
                    try? fm.removeItem(at: tempURL)
                    throw SiteCapabilityProblem("Refusing to overwrite symbolic link '\(destination.path)'.")
                }
                _ = try fm.replaceItemAt(destination, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destination)
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }

    private static let genericTableDomExtractorJS = #"""
    const grid = document.querySelector('table, [role="table"], [role="grid"]');
    if (!grid) {
      return { containerFound: false, headers: [], rows: [] };
    }
    let headerCells = Array.from(grid.querySelectorAll('thead th, [role="columnheader"]'));
    if (headerCells.length === 0) {
      const firstRow = grid.querySelector("tr");
      if (firstRow) headerCells = Array.from(firstRow.querySelectorAll("th, td"));
    }
    const headers = headerCells.slice(0, 32).map((c) => (c.innerText || c.textContent || "").trim());
    const rowNodes = Array.from(grid.querySelectorAll('tbody tr, [role="row"]')).slice(0, 200);
    const rows = [];
    for (const row of rowNodes) {
      if (row.querySelector('th, [role="columnheader"]')) continue;
      const cells = Array.from(row.querySelectorAll('td, [role="gridcell"], [role="cell"]'))
        .slice(0, 32)
        .map((c) => (c.innerText || c.textContent || "").trim());
      if (cells.length > 0 && cells.some((c) => c.length > 0)) rows.push(cells);
    }
    return { containerFound: true, headers, rows };
    """#

    private static func genericArticleDomExtractorJS(selector: String) -> String {
        let encoded = (try? JSONEncoder().encode(selector)).map { String(decoding: $0, as: UTF8.self) } ?? "\"article\""
        return """
        const sel = \(encoded);
        const nodes = Array.from(document.querySelectorAll(sel)).slice(0, 100);
        const items = nodes.map((el) => {
          const link = el.querySelector('a[href]');
          return {
            text: (el.innerText || el.textContent || '').trim().slice(0, 400),
            href: link ? (link.getAttribute('href') || '') : ''
          };
        }).filter((item) => item.text.length > 0);
        return { containerFound: nodes.length > 0, items };
        """
    }
}
