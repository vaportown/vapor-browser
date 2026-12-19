// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import CryptoKit
import Foundation
import VaporBrowserCore
import VaporBrowserUI
import WebKit

private struct SubjectProbeJSEnvelope: Decodable {
    let signedOut: Bool
    let cookieValue: String?
    let rawHandle: String?
    let viewerId: String?
}

private struct WebMCPJSEnvelope: Decodable {
    let found: Bool
    let value: JSONValue?
    let error: String?
}

private struct WarmFetchJSEnvelope: Decodable {
    let ok: Bool
    let status: Int?
    let retryAfter: String?
    let mimeType: String?
    let body: String?
    let error: String?
}

private struct UIStepJSEnvelope: Decodable {
    let ok: Bool
    let matched: Bool?
    let error: String?
}

/// Live WebKit implementation of `SiteCapabilityHostDriver` executing the 4-rung escalation ladder
/// inside persistent profile tabs without copying authentication secrets out of WebKit.
@MainActor
public final class WebKitCapabilityDriver: SiteCapabilityHostDriver {
    public static let isolatedWorldName = "VaporBrowserSiteCap"

    private let engine: WebKitEngine
    private let traffic = CapabilityPageTraffic()

    public init(engine: WebKitEngine) {
        WebKitNetworkTap.installHook()
        self.engine = engine
    }

    public func acquireTab(
        profile: String,
        explicitTabId: String?,
        origin: String,
        entryPath: String?
    ) async throws -> (tabId: String, openedTemporary: Bool) {
        WebKitNetworkTap.installHook()

        let normalizedEntryPath: String?
        if let entryPath, !entryPath.isEmpty {
            normalizedEntryPath = entryPath.hasPrefix("/") ? entryPath : "/" + entryPath
        } else {
            normalizedEntryPath = nil
        }
        let destinationURL = origin + (normalizedEntryPath ?? "/")

        if let explicitTabId, !explicitTabId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let tabId = explicitTabId.trimmingCharacters(in: .whitespacesAndNewlines)
            let tab = try engine.workflowTab(tabId)
            guard tab.inFlightCount == 0, !tab.hasActiveHandoff, !tab.workflowActive else {
                throw SiteCapabilityProblem("The tab is in use. Wait for the current action or sign-in to finish.")
            }
            let expectedProfile = StoreId.isEphemeralProfile(profile)
                ? profile.trimmingCharacters(in: .whitespacesAndNewlines)
                : try StoreId.normalizeProfile(profile)
            guard tab.profile == expectedProfile else {
                throw SiteCapabilityProblem(
                    "Tab '\(tabId)' belongs to profile '\(tab.profile)', expected '\(expectedProfile)'."
                )
            }
            let currentURL = tab.webView.url
            let currentOrigin = try? LearnedWorkflow.origin(of: currentURL)
            let isBlank = currentURL == nil
                || currentURL?.absoluteString.isEmpty == true
                || currentURL?.absoluteString == "about:blank"
            // A fresh, admitted attempt must not reapply the wait from a previous response.
            if currentOrigin != origin || tab.delegate.reportedMainFrameStop || (normalizedEntryPath != nil && isBlank) {
                _ = try await engine.navigate(tabId: tabId, url: destinationURL)
            }
            return (tabId, false)
        }

        let normalizedProfile = try StoreId.normalizeProfile(profile)
        let candidates = engine.openTabHandles(profile: normalizedProfile).filter { handle in
            handle.inFlightCount == 0
                && handle.delegate.mainFrameStop == nil
                && !handle.isHumanHeld
                && !handle.workflowActive
                && (try? LearnedWorkflow.origin(of: handle.webView.url)) == origin
        }

        let chosen = candidates.last(where: { !$0.webView.isLoading && Self.matchesEntryPath($0, normalizedEntryPath) })
            ?? candidates.last(where: { Self.matchesEntryPath($0, normalizedEntryPath) })
            ?? candidates.last(where: { !$0.webView.isLoading })
            ?? candidates.last

        if let chosen {
            if let normalizedEntryPath, !Self.matchesEntryPath(chosen, normalizedEntryPath) {
                _ = try await engine.navigate(tabId: chosen.tabId, url: origin + normalizedEntryPath)
            }
            return (chosen.tabId, false)
        }

        let opened = try await engine.openTab(
            url: destinationURL,
            profile: normalizedProfile,
            ephemeral: false,
            keepOpenOnTimeout: true,
            agentSessionID: nil,
            reason: "site-capability"
        )
        return (opened.tabId, true)
    }

    public func ignoreRefusals(pathPrefixes: [String]) async {
        traffic.ignoredRefusalPaths = pathPrefixes
    }

    public func releaseTemporaryTab(tabId: String) async {
        if let tab = try? engine.workflowTab(tabId), tab.isHumanHeld {
            return
        }
        _ = try? await engine.closeTab(tabId: tabId)
    }

    public func probeSubject(
        tabId: String,
        expectedOrigin: String,
        probe: SubjectProbeSpec?
    ) async throws -> ViewerSubjectSnapshot {
        try await engine.withBusyTab(tabId: tabId) { tab in
            let liveURL = tab.webView.url
            let urlString = liveURL?.absoluteString ?? ""
            let liveOrigin = (try? LearnedWorkflow.origin(of: liveURL)) ?? ""
            try self.traffic.bind(origin: liveOrigin, to: tab)

            if let probe, probe.signedOutOrigins.contains(liveOrigin) {
                return ViewerSubjectSnapshot(
                    origin: liveOrigin,
                    url: urlString,
                    signedOut: true,
                    subject: nil,
                    handle: nil
                )
            }

            guard liveOrigin == expectedOrigin, let probe else {
                return ViewerSubjectSnapshot(
                    origin: liveOrigin,
                    url: urlString,
                    signedOut: false,
                    subject: nil,
                    handle: nil
                )
            }

            var subject: String?
            if let cookieName = probe.cookieName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !cookieName.isEmpty,
               let pageHost = liveURL?.host,
               !pageHost.isEmpty
            {
                let allCookies = await tab.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                let referenceDate = Date()
                let matching = allCookies.filter { cookie in
                    guard cookie.name == cookieName, !cookie.value.isEmpty else { return false }
                    if let expires = cookie.expiresDate, expires <= referenceDate { return false }
                    return Self.cookieDomainMatches(cookieDomain: cookie.domain, host: pageHost)
                }.sorted { lhs, rhs in
                    if lhs.domain.count != rhs.domain.count { return lhs.domain.count > rhs.domain.count }
                    return lhs.path.count > rhs.path.count
                }
                if let bestCookie = matching.first {
                    subject = Self.opaqueCookieSubject(
                        domain: bestCookie.domain,
                        name: bestCookie.name,
                        value: bestCookie.value
                    )
                }
            }

            var signedOut = false
            var handle: String?
            let hasHandleSelector = !(probe.handleSelector?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let needsViewerId = probe.viewerIdSelector != nil || probe.viewerIdStorageKey != nil
            let maxAttempts = hasHandleSelector || needsViewerId ? 8 : 1
            for attempt in 0..<maxAttempts {
                try self.traffic.check(tab)
                // Never combine an ID and a handle from different page snapshots.
                if needsViewerId { subject = nil }
                handle = nil
                let rawProbeResult = try? await tab.webView.callAsyncJavaScript(
                    self.traffic.scoped(Self.subjectProbeJS),
                    arguments: [
                        "cookieName": subject == nil ? (probe.cookieName ?? "") : "",
                        "handleSelector": probe.handleSelector ?? "",
                        "handleAttribute": probe.handleAttribute ?? "",
                        "viewerIdSelector": probe.viewerIdSelector ?? "",
                        "viewerIdAttribute": probe.viewerIdAttribute ?? "",
                        "viewerIdStorageKey": probe.viewerIdStorageKey ?? "",
                        "viewerIdStoragePattern": probe.viewerIdStoragePattern ?? "",
                        "signedOutSelector": probe.signedOutSelector ?? "",
                    ],
                    in: nil,
                    contentWorld: .world(name: Self.isolatedWorldName)
                )

                if let jsonText = rawProbeResult as? String,
                   let decoded = try? JSONDecoder().decode(SubjectProbeJSEnvelope.self, from: Data(jsonText.utf8))
                {
                    signedOut = decoded.signedOut
                    if subject == nil,
                       let cookieName = probe.cookieName?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !cookieName.isEmpty,
                       let docCookieVal = decoded.cookieValue,
                       !docCookieVal.isEmpty,
                       let pageHost = liveURL?.host
                    {
                        subject = Self.opaqueCookieSubject(domain: pageHost, name: cookieName, value: docCookieVal)
                    }
                    if needsViewerId, let id = decoded.viewerId,
                       id.range(of: #"^[A-Za-z0-9_.-]{1,64}\z"#, options: .regularExpression) != nil {
                        subject = "@" + id.lowercased()
                    }
                    if let rawHandle = decoded.rawHandle, !needsViewerId || subject != nil {
                        handle = Self.normalizeViewerHandle(rawHandle)
                    }
                }

                let ready = (!hasHandleSelector || handle != nil) && (!needsViewerId || subject != nil)
                if signedOut || ready || attempt + 1 >= maxAttempts {
                    break
                }
                try? await Task.sleep(for: .milliseconds(150))
            }

            try self.traffic.check(tab)
            if !needsViewerId, subject == nil, let handle {
                subject = handle.lowercased()
            }

            return ViewerSubjectSnapshot(
                origin: liveOrigin,
                url: urlString,
                signedOut: signedOut,
                subject: subject,
                handle: handle
            )
        }
    }

    public func tryWebMCP(
        tabId: String,
        toolName: String,
        params: [String: JSONValue]
    ) async throws -> JSONValue? {
        let trimmedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTool.isEmpty else { return nil }
        let paramsJSON = try Self.encodeJSONString(JSONValue.object(params))

        return try await engine.withBusyTab(tabId: tabId) { tab in
            try await self.traffic.beforeAction(on: tab)
            let raw = try await tab.webView.callAsyncJavaScript(
                self.traffic.scoped(Self.tryWebMCPJS),
                arguments: [
                    "toolName": trimmedTool,
                    "paramsJSON": paramsJSON,
                ],
                in: nil,
                contentWorld: .page
            )
            try self.traffic.check(tab)
            guard let jsonText = raw as? String,
                  let envelope = try? JSONDecoder().decode(WebMCPJSEnvelope.self, from: Data(jsonText.utf8))
            else {
                return nil
            }
            if !envelope.found {
                return nil
            }
            if let errorMessage = envelope.error {
                throw SiteCapabilityProblem("WebMCP tool '\(trimmedTool)' failed: \(errorMessage)")
            }
            return envelope.value ?? .null
        }
    }

    public func readNetworkTap(
        tabId: String,
        allowedOrigins: Set<String>,
        urlSubstrings: [String],
        bodySubstrings: [String],
        scrollPages: Int,
        waitMs: Int,
        preSteps: [CapabilityUIStep],
        params: [String: JSONValue]
    ) async throws -> [NetworkTapExchange] {
        let initialTab = try engine.workflowTab(tabId)
        guard !urlSubstrings.isEmpty else { return [] }
        guard let tabOrigin = try? LearnedWorkflow.origin(of: initialTab.webView.url) else {
            return []
        }

        let effectiveAllowedOrigins = allowedOrigins.isEmpty ? [tabOrigin] : allowedOrigins

        func matches(_ exchange: NetworkTapExchange) -> Bool {
            guard let exURL = URL(string: exchange.url),
                  let exOrigin = try? LearnedWorkflow.origin(of: exURL),
                  effectiveAllowedOrigins.contains(exOrigin) else { return false }
            return urlSubstrings.contains { !$0.isEmpty && exchange.url.contains($0) }
        }
        func wanted(_ exchange: NetworkTapExchange) -> Bool {
            matches(exchange) && (bodySubstrings.isEmpty || bodySubstrings.contains {
                !$0.isEmpty && exchange.responseBody.contains($0)
            })
        }
        // With body substrings, keep wanted responses between steps too, so a
        // stream of other responses cannot push them out of the tab's ring.
        func matchingExchanges(in tab: TabHandle) -> [NetworkTapExchange] {
            var bySequence: [UInt64: NetworkTapExchange] = [:]
            for exchange in traffic.collected + tab.networkTapExchanges.filter(wanted) {
                bySequence[exchange.sequence] = exchange
            }
            return bySequence.values.sorted { $0.sequence < $1.sequence }
        }

        let collecting: ((NetworkTapExchange) -> Bool)? = bodySubstrings.isEmpty ? nil : { wanted($0) }
        traffic.watch(matches, collecting: collecting)
        func checkResponses() throws {
            try traffic.check(engine.workflowTab(tabId))
        }
        try checkResponses()
        if !preSteps.isEmpty {
            _ = try await executeSteps(
                tabId: tabId,
                origin: tabOrigin,
                steps: preSteps,
                params: params,
                attachments: []
            )
        }

        let clampedWaitMs = min(max(waitMs, 0), 15_000)
        if clampedWaitMs > 0 {
            let deadline = ContinuousClock.now + .milliseconds(clampedWaitMs)
            // Collected responses can predate the steps, so wait for the last
            // page a scroll asked for: one second without a new wanted response.
            var lastCount = 0
            var quietSince = ContinuousClock.now
            while collecting != nil {
                try checkResponses()
                let count = matchingExchanges(in: try engine.workflowTab(tabId)).count
                if count != lastCount { lastCount = count; quietSince = .now }
                if (count > 0 && ContinuousClock.now - quietSince >= .seconds(1)) || ContinuousClock.now >= deadline { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            while collecting == nil {
                let currentTab = try engine.workflowTab(tabId)
                if !matchingExchanges(in: currentTab).isEmpty {
                    // Allow co-dispatched sibling API calls (for example Ahrefs /v4/ke* fan-out) a brief settle window.
                    try? await Task.sleep(for: .milliseconds(350))
                    break
                }
                if ContinuousClock.now >= deadline {
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } else if scrollPages == 0 {
            let currentTab = try engine.workflowTab(tabId)
            if matchingExchanges(in: currentTab).isEmpty {
                try? await Task.sleep(for: .milliseconds(35))
            }
        }

        if scrollPages > 0 {
            let clampedPages = min(max(scrollPages, 1), 50)
            for _ in 0..<clampedPages {
                try Task.checkCancellation()
                try checkResponses()
                try await traffic.beforeAction(on: engine.workflowTab(tabId))
                _ = try await engine.scroll(
                    request: ScrollRequest(tabId: tabId, direction: "down", pages: 1.3, count: 1, settleMs: 500),
                    expectedOrigin: tabOrigin
                )
            }
            // Let the final scroll-triggered pagination XHR/fetch complete.
            try? await Task.sleep(for: .milliseconds(450))
        }

        try checkResponses()
        let finalTab = try engine.workflowTab(tabId)
        return matchingExchanges(in: finalTab)
    }

    public func discoverGraphQLQueryId(
        tabId: String,
        operationName: String,
        bundleGlobals: [String]
    ) async throws -> String? {
        try await engine.withBusyTab(tabId: tabId) { tab in
            try self.traffic.check(tab)
            return await WebKitNetworkTap.discoverGraphQLQueryId(
                in: tab.webView,
                exchanges: tab.networkTapExchanges,
                operationName: operationName,
                bundleGlobals: bundleGlobals
            )
        }
    }

    public func executeWarmFetch(
        tabId: String,
        expectedOrigin: String,
        allowedOrigins: Set<String>,
        request: WarmFetchRequest
    ) async throws -> WarmFetchResponse {
        guard request.path.hasPrefix("/"),
              !request.path.hasPrefix("//"),
              !request.path.hasPrefix("/\\"),
              !request.path.contains("://")
        else {
            throw SiteCapabilityProblem(
                "Warm fetch path '\(request.path)' must be a relative path starting with '/'."
            )
        }
        let effectiveAllowed = allowedOrigins.isEmpty ? [expectedOrigin] : allowedOrigins.union([expectedOrigin])
        let targetOrigin: String
        if let rawOrigin = request.origin?.trimmingCharacters(in: .whitespacesAndNewlines), !rawOrigin.isEmpty {
            guard let parsed = URL(string: rawOrigin),
                  let normalized = try? LearnedWorkflow.origin(of: parsed),
                  effectiveAllowed.contains(normalized),
                  SiteCapabilityOriginPolicy.isSameSiteOrLoopback(
                      baseOrigin: expectedOrigin,
                      candidateOrigin: normalized
                  )
            else {
                throw SiteCapabilityProblem("Warm fetch origin '\(rawOrigin)' is not an allowlisted same-site origin.")
            }
            targetOrigin = normalized
        } else {
            targetOrigin = expectedOrigin
        }

        let method = request.method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"].contains(method) else {
            throw SiteCapabilityProblem("Unsupported warm fetch HTTP method '\(request.method)'.")
        }
        for (headerKey, headerVal) in request.headers {
            guard !headerKey.contains("\r"), !headerKey.contains("\n"),
                  !headerVal.contains("\r"), !headerVal.contains("\n")
            else {
                throw SiteCapabilityProblem("Warm fetch headers must not contain control characters.")
            }
        }
        for mirror in request.cookieMirrors {
            guard !mirror.cookieName.isEmpty, !mirror.headerName.isEmpty,
                  !mirror.headerName.contains("\r"), !mirror.headerName.contains("\n")
            else {
                throw SiteCapabilityProblem("Invalid cookie mirror specification on warm fetch.")
            }
        }

        let requestJSON = try Self.encodeJSONString(
            WarmFetchRequest(
                origin: targetOrigin,
                path: request.path,
                method: method,
                headers: request.headers,
                cookieMirrors: request.cookieMirrors,
                body: request.body
            )
        )
        let allowedOriginsJSON = try Self.encodeJSONString(Array(effectiveAllowed).sorted())

        return try await engine.withBusyTab(tabId: tabId) { tab in
            let currentOrigin = (try? LearnedWorkflow.origin(of: tab.webView.url)) ?? ""
            guard currentOrigin == expectedOrigin else {
                throw SiteCapabilityProblem(
                    "Tab '\(tabId)' is on origin '\(currentOrigin)', expected '\(expectedOrigin)'."
                )
            }
            try await self.traffic.beforeAction(on: tab)
            let raw = try await tab.webView.callAsyncJavaScript(
                self.traffic.scoped(Self.warmFetchJS),
                arguments: [
                    "requestJSON": requestJSON,
                    "allowedOriginsJSON": allowedOriginsJSON,
                ],
                in: nil,
                contentWorld: .page
            )
            try self.traffic.check(tab)
            guard let jsonText = raw as? String,
                  let envelope = try? JSONDecoder().decode(WarmFetchJSEnvelope.self, from: Data(jsonText.utf8))
            else {
                throw SiteCapabilityProblem("Unexpected JavaScript response from warm fetch.")
            }
            if !envelope.ok {
                throw SiteCapabilityProblem(envelope.error ?? "In-tab warm fetch failed.")
            }
            let rawBody = envelope.body ?? ""
            let cappedBody = Self.truncateUTF8(rawBody, maxBytes: NetworkTapExchange.maxBodyBytes)
            return WarmFetchResponse(
                status: envelope.status ?? 0,
                mimeType: envelope.mimeType ?? "",
                body: cappedBody,
                retryAfterMs: CapabilityHTTPStop.delay(envelope.retryAfter)
            )
        }
    }

    public func executeUIMacro(
        tabId: String,
        origin: String,
        steps: [CapabilityUIStep],
        params: [String: JSONValue],
        attachments: [CapabilityAttachment] = [],
        domExtractorJS: String?
    ) async throws -> JSONValue {
        let executedCount = try await executeSteps(
            tabId: tabId,
            origin: origin,
            steps: steps,
            params: params,
            attachments: attachments
        )

        if let domExtractorJS, !domExtractorJS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await readPage(tabId: tabId, script: domExtractorJS, params: params)
        }

        return .object([
            "ok": .bool(true),
            "stepsCompleted": .int(Int64(executedCount)),
        ])
    }

    private func executeSteps(
        tabId: String,
        origin: String,
        steps: [CapabilityUIStep],
        params: [String: JSONValue],
        attachments: [CapabilityAttachment]
    ) async throws -> Int {
        var usedFilePickerSuppression = false
        await installOffscreenAnimationPump(tabId: tabId, incrementDepth: true)
        do {
            let executedCount = try await executeStepsLoop(
                tabId: tabId,
                origin: origin,
                steps: steps,
                params: params,
                attachments: attachments,
                usedFilePickerSuppression: &usedFilePickerSuppression,
                allowRepeatGroup: true
            )
            if usedFilePickerSuppression {
                await cleanupFilePickerSuppression(tabId: tabId)
            }
            await cleanupOffscreenAnimationPump(tabId: tabId)
            return executedCount
        } catch {
            if usedFilePickerSuppression {
                await cleanupFilePickerSuppression(tabId: tabId)
            }
            await cleanupOffscreenAnimationPump(tabId: tabId)
            throw error
        }
    }

    private func executeStepsLoop(
        tabId: String,
        origin: String,
        steps: [CapabilityUIStep],
        params: [String: JSONValue],
        attachments: [CapabilityAttachment],
        usedFilePickerSuppression: inout Bool,
        allowRepeatGroup: Bool
    ) async throws -> Int {
        var executedCount = 0
        for step in steps {
            if !Self.shouldRunStep(step, params: params) {
                continue
            }
            if step.onlyWhenAttachmentsPresent == true && attachments.isEmpty {
                continue
            }
            let presentSel = step.whenSelectorPresent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let absentSel = step.whenSelectorAbsent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if step.kind != .navigate || !presentSel.isEmpty || !absentSel.isEmpty {
                try verifyTabOrigin(tabId: tabId, expectedOrigin: origin)
            }
            if !presentSel.isEmpty {
                let isPresent = try await hasVisibleSelector(tabId: tabId, selector: presentSel)
                if !isPresent {
                    continue
                }
            }
            if !absentSel.isEmpty {
                let isPresent = try await hasVisibleSelector(tabId: tabId, selector: absentSel)
                if isPresent {
                    continue
                }
            }

            switch step.kind {
            case .navigate:
                guard allowRepeatGroup else {
                    throw SiteCapabilityProblem("Navigate UI step is not permitted inside a repeat_group.")
                }
                guard let template = step.pathTemplate else {
                    throw SiteCapabilityProblem("UI navigate step requires a pathTemplate.")
                }
                let expandedPath = try Self.expandPathTemplate(template, params: params)
                let destination = origin + expandedPath
                guard let destinationURL = URL(string: destination),
                      (try? LearnedWorkflow.origin(of: destinationURL)) == origin
                else {
                    throw SiteCapabilityProblem("UI navigate target '\(expandedPath)' escaped origin '\(origin)'.")
                }
                try await traffic.beforeAction(on: engine.workflowTab(tabId))
                _ = try await engine.navigate(tabId: tabId, url: destination)
                await installOffscreenAnimationPump(tabId: tabId, incrementDepth: false)
                if let settleMs = step.settleMs, settleMs > 0 {
                    try await Task.sleep(for: .milliseconds(min(settleMs, 5_000)))
                }

            case .waitFor:
                guard let rawLocator = step.locator, rawLocator.isNonEmpty else {
                    throw SiteCapabilityProblem("UI wait_for step requires a SemanticLocator.")
                }
                let locator = try Self.resolveLocator(rawLocator, params: params)
                let timeoutMs = min(max(step.timeoutMs ?? 5_000, 50), 30_000)
                let locatorJSON = try Self.encodeJSONString(locator)
                let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
                let condition = PageCondition(
                    world: .world(name: Self.isolatedWorldName),
                    arguments: ["locatorJSON": locatorJSON],
                    setup: Self.semanticLocatorJS + "\nconst locator = JSON.parse(locatorJSON);",
                    predicate: "return Boolean(resolveSemanticLocator(locator, observe));"
                )
                let matched = try await waitForCondition(condition, tabId: tabId, origin: origin, until: deadline)
                if !matched {
                    throw SiteCapabilityProblem("Timed out after \(timeoutMs)ms waiting for UI locator.")
                }
                if let settleMs = step.settleMs, settleMs > 0 {
                    try await Task.sleep(for: .milliseconds(min(settleMs, 5_000)))
                }

            case .scroll:
                let direction = (step.value?.isEmpty == false) ? step.value! : "down"
                let toItems = step.itemsPerScroll != nil
                let count = toItems ? Self.resolveItemScrollCount(step: step, params: params)
                    : Self.resolveScrollCount(step: step, params: params)
                let pages = min(max(step.pages ?? 1.0, 0.1), 20.0)
                let settleMs = min(max(step.settleMs ?? 250, 0), 5_000)
                let resolvedSelector = try step.locator.map { try Self.resolveLocator($0, params: params) }?.cssSelector
                var lastHeight: Double?
                var stalls = 0
                for _ in 0..<count {
                    try verifyTabOrigin(tabId: tabId, expectedOrigin: origin)
                    try await traffic.beforeAction(on: engine.workflowTab(tabId))
                    let result = try await engine.scroll(
                        request: ScrollRequest(
                            tabId: tabId, direction: direction, pages: pages, count: 1,
                            selector: resolvedSelector, countSelector: nil, settleMs: settleMs
                        ),
                        expectedOrigin: origin,
                        appearVisible: step.appearVisible == true
                    )
                    // A list that stays at its end without growing for two scrolls has no more items.
                    guard toItems else { continue }
                    let atEnd = direction == "up" ? result.scrollY <= 0 : result.atBottom
                    stalls = atEnd && lastHeight.map({ result.scrollHeight <= $0 }) == true ? stalls + 1 : 0
                    lastHeight = result.scrollHeight
                    if stalls >= 2 { break }
                }

            case .checkedClick, .checkedFill:
                guard let locator = step.locator else {
                    throw SiteCapabilityProblem("A checked action requires a scoped locator.")
                }
                let program = try CheckedUIAction.program(for: step)
                let resolved = try Self.resolveLocator(locator, params: params)
                let value = step.kind == .checkedFill ? try Self.resolveFillText(step: step, params: params) : ""
                try Task.checkCancellation()
                try await engine.withBusyTab(tabId: tabId) { tab in
                    try await self.traffic.beforeAction(on: tab)
                    let result = try await tab.webView.callAsyncJavaScript(
                        program,
                        arguments: [
                            "expectedOrigin": origin,
                            "locatorJSON": try Self.encodeJSONString(resolved),
                            "params": Self.toFoundationObject(params),
                            "valueText": value,
                        ],
                        in: nil,
                        contentWorld: .world(name: Self.isolatedWorldName)
                    )
                    self.engine.bumpSnapshotEpochOnScroll(tabId: tabId)
                    guard result as? Bool == true else {
                        throw SiteCapabilityProblem("The page changed before the action. Review the target and any draft before retrying.")
                    }
                }
                if let settleMs = step.settleMs, settleMs > 0 {
                    try await Task.sleep(for: .milliseconds(min(settleMs, 5_000)))
                }

            case .click:
                guard let rawLocator = step.locator, rawLocator.isNonEmpty else {
                    throw SiteCapabilityProblem("UI click step requires a SemanticLocator.")
                }
                let usesItemPlaceholder = Self.locatorUsesItemPlaceholder(rawLocator)
                if let rawParamName = step.paramName {
                    guard allowRepeatGroup else {
                        throw SiteCapabilityProblem("Multi-item click step with paramName is not permitted inside a repeat_group.")
                    }
                    let paramName = rawParamName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard (1...48).contains(paramName.utf8.count),
                          paramName.utf8.allSatisfy({
                              (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
                          })
                    else {
                        throw SiteCapabilityProblem("Invalid paramName '\(rawParamName)' for multi-item UI click step.")
                    }
                    guard usesItemPlaceholder else {
                        throw SiteCapabilityProblem("UI click step with paramName '\(paramName)' requires a {{item}} placeholder in its SemanticLocator.")
                    }
                    let items = try Self.resolveMultiClickItems(paramName: paramName, params: params)
                    let actionKind = step.suppressFilePicker == true ? "click_suppress_file_picker" : "click"
                    if step.suppressFilePicker == true {
                        usedFilePickerSuppression = true
                    }
                    for item in items {
                        var itemParams = params
                        itemParams["item"] = .string(item)
                        let itemLocator = try Self.resolveLocator(rawLocator, params: itemParams)
                        try await performDOMStep(
                            tabId: tabId,
                            actionKind: actionKind,
                            locator: itemLocator,
                            valueText: "",
                            settleMs: step.settleMs ?? 80
                        )
                        try verifyTabOrigin(tabId: tabId, expectedOrigin: origin)
                    }
                } else {
                    guard !usesItemPlaceholder || !allowRepeatGroup else {
                        throw SiteCapabilityProblem("UI click locator uses {{item}} placeholder without paramName.")
                    }
                    let locator = try Self.resolveLocator(rawLocator, params: params)
                    if step.suppressFilePicker == true {
                        usedFilePickerSuppression = true
                    }
                    try await performDOMStep(
                        tabId: tabId,
                        actionKind: step.suppressFilePicker == true ? "click_suppress_file_picker" : "click",
                        locator: locator,
                        valueText: "",
                        settleMs: step.settleMs ?? 80
                    )
                }

            case .fill:
                guard let rawLocator = step.locator, rawLocator.isNonEmpty else {
                    throw SiteCapabilityProblem("UI fill step requires a SemanticLocator.")
                }
                let locator = try Self.resolveLocator(rawLocator, params: params)
                let fillValue = try Self.resolveFillText(step: step, params: params)
                try await performDOMStep(
                    tabId: tabId,
                    actionKind: "fill",
                    locator: locator,
                    valueText: fillValue,
                    settleMs: step.settleMs ?? 50
                )

            case .press:
                let resolvedLocator = try step.locator.map { try Self.resolveLocator($0, params: params) }
                let keyName = Self.resolvePressKey(step: step, params: params)
                try await performDOMStep(
                    tabId: tabId,
                    actionKind: "press",
                    locator: resolvedLocator,
                    valueText: keyName,
                    settleMs: step.settleMs ?? 80
                )

            case .attachFiles:
                guard !attachments.isEmpty else {
                    continue
                }
                guard let rawLocator = step.locator, rawLocator.isNonEmpty else {
                    throw SiteCapabilityProblem("UI attach_files step requires a SemanticLocator.")
                }
                let locator = try Self.resolveLocator(rawLocator, params: params)
                try await performAttachFilesStep(
                    tabId: tabId,
                    origin: origin,
                    locator: locator,
                    attachments: attachments,
                    readySelector: step.value,
                    timeoutMs: step.timeoutMs ?? 20_000,
                    settleMs: step.settleMs ?? 800
                )

            case .repeatGroup:
                guard allowRepeatGroup else {
                    throw SiteCapabilityProblem("Nested repeat_group UI steps are not permitted.")
                }
                guard let rawParamName = step.paramName?.trimmingCharacters(in: .whitespacesAndNewlines),
                      (1...48).contains(rawParamName.utf8.count),
                      rawParamName.utf8.allSatisfy({
                          (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
                      })
                else {
                    throw SiteCapabilityProblem("UI repeat_group step requires a valid alphanumeric/underscore paramName.")
                }
                guard let childSteps = step.steps, (1...8).contains(childSteps.count) else {
                    throw SiteCapabilityProblem("UI repeat_group step requires between 1 and 8 child steps.")
                }
                let items = try Self.resolveRepeatGroupItems(paramName: rawParamName, params: params)
                for (idx, item) in items.enumerated() {
                    var iterParams = params
                    iterParams["item"] = .string(item)
                    iterParams["index"] = .string("\(idx)")
                    iterParams["index1"] = .string("\(idx + 1)")
                    iterParams["isFirst"] = .string(idx == 0 ? "true" : "false")
                    iterParams["isLast"] = .string(idx == items.count - 1 ? "true" : "false")
                    _ = try await executeStepsLoop(
                        tabId: tabId,
                        origin: origin,
                        steps: childSteps,
                        params: iterParams,
                        attachments: attachments,
                        usedFilePickerSuppression: &usedFilePickerSuppression,
                        allowRepeatGroup: false
                    )
                    try verifyTabOrigin(tabId: tabId, expectedOrigin: origin)
                }
                if let settleMs = step.settleMs, settleMs > 0 {
                    try await Task.sleep(for: .milliseconds(min(settleMs, 5_000)))
                }
            }

            executedCount += 1
            try verifyTabOrigin(tabId: tabId, expectedOrigin: origin)
        }
        return executedCount
    }

    private func installOffscreenAnimationPump(tabId: String, incrementDepth: Bool) async {
        _ = try? await engine.withBusyTab(tabId: tabId) { tab in
            _ = try? await tab.webView.callAsyncJavaScript(
                Self.installOffscreenAnimationPumpJS,
                arguments: ["incrementDepth": incrementDepth],
                in: nil,
                contentWorld: .page
            )
        }
    }

    private func cleanupOffscreenAnimationPump(tabId: String) async {
        _ = try? await engine.withBusyTab(tabId: tabId) { tab in
            _ = try? await tab.webView.callAsyncJavaScript(
                Self.cleanupOffscreenAnimationPumpJS,
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
        }
    }

    private func cleanupFilePickerSuppression(tabId: String) async {
        _ = try? await engine.withBusyTab(tabId: tabId) { tab in
            _ = try? await tab.webView.callAsyncJavaScript(
                "if (typeof window.__vaporRestoreFilePicker === 'function') { window.__vaporRestoreFilePicker(); } return true;",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
        }
    }

    private func hasVisibleSelector(tabId: String, selector: String) async throws -> Bool {
        try await engine.withBusyTab(tabId: tabId) { tab in
            let raw = try await tab.webView.callAsyncJavaScript(
                Self.hasVisibleSelectorJS,
                arguments: ["selector": selector],
                in: nil,
                contentWorld: .world(name: Self.isolatedWorldName)
            )
            guard let text = raw as? String,
                  let env = try? JSONDecoder().decode(UIStepJSEnvelope.self, from: Data(text.utf8))
            else {
                throw SiteCapabilityProblem("Unexpected JavaScript response evaluating selector guard '\(selector)'.")
            }
            guard env.ok else {
                throw SiteCapabilityProblem(env.error ?? "Invalid selector guard '\(selector)'.")
            }
            return env.matched == true
        }
    }

    private static func shouldRunStep(_ step: CapabilityUIStep, params: [String: JSONValue]) -> Bool {
        guard let whenParam = step.whenParam?.trimmingCharacters(in: .whitespacesAndNewlines),
              !whenParam.isEmpty
        else {
            return true
        }
        guard let rawVal = params[whenParam] else {
            return false
        }
        if case .array(let items) = rawVal {
            guard step.whenEquals == nil else {
                return false
            }
            return !items.isEmpty
        }
        guard let actual = scalarString(from: rawVal) else {
            return false
        }
        if let expected = step.whenEquals {
            return actual.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return !actual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func promptWriteApproval(
        tabId: String,
        capability: CapabilityId,
        summary: String
    ) async throws -> WriteApprovalAnswer {
        try await engine.withBusyTab(tabId: tabId) { tab in
            // The presenter reads presence first: it may hold the window while the person is away or
            // typing, open it behind a call, or show it without focus during video.
            try await self.engine.presentWindowAfterPresence(
                for: tab,
                message: "Review and confirm \(capability.rawValue), then choose Confirm write.",
                resetDefaultIfNil: true,
                approval: true
            )
            defer { tab.handoffSession.returnToAgent() }
            let answer = await tab.workflowPrompt.reviewWhenShown(
                in: tab.window,
                title: "Confirm \(capability.rawValue)",
                detail: summary,
                accept: "Confirm write",
                timeout: Self.writeReviewPresentationTimeout,
                // The window may have just appeared under the pointer: a click aimed at what was
                // there must not land on Confirm write.
                armAfter: .milliseconds(500),
                stillWanted: { tab.hasActiveHandoff },
                waitingReason: { Self.waitingReason(tab.presentation) }
            )
            switch answer {
            case .accepted: return .approved
            case .declined: return .declined
            case .notShown(let reason):
                // Drop the queued window so it does not appear later without its review.
                WindowPresenter.shared.forget(tab)
                return .notShown(reason)
            }
        }
    }

    /// Why a write review's window is still hidden, in the words `op confirm` reports.
    static func waitingReason(_ outcome: PresentationOutcome?) -> String? {
        guard let outcome else { return nil }
        switch outcome.mode {
        case .waitingForReturn: return "waiting for the person to return: \(outcome.reason ?? "away")"
        case .waitingForTypingPause: return "waiting for a pause: \(outcome.reason ?? "the person is typing")"
        case .waitingForTurn: return "waiting for another agent to finish: \(outcome.reason ?? "in line")"
        case .shown, .shownWithoutFocus, .shownBehind: return outcome.reason.map { "the window was hidden after it was shown (\($0))" }
        }
    }

    /// How long a write review waits for the presenter to show its window. A plan lives 15 minutes.
    static let writeReviewPresentationTimeout: Duration = .seconds(300)

    public func readbackWriteDom(
        tabId: String,
        script: String,
        params: [String: JSONValue]
    ) async throws -> JSONValue {
        try await readPage(tabId: tabId, script: script, params: params)
    }

    private func readPage(tabId: String, script: String, params: [String: JSONValue]) async throws -> JSONValue {
        try await engine.withBusyTab(tabId: tabId) { tab in
            try self.traffic.check(tab)
            let actions = CapabilityPageTraffic.PageActions(tab, traffic: self.traffic)
            defer { actions.close() }
            let raw: Any?
            do {
                raw = try await tab.webView.callAsyncJavaScript(
                    self.traffic.scoped(CapabilityPageTraffic.guarded(script)),
                    arguments: ["params": Self.toFoundationObject(params), "actionChannel": actions.name],
                    in: nil,
                    contentWorld: actions.world
                )
            } catch {
                if let failure = actions.failure { throw failure }
                try self.traffic.check(tab)
                throw error
            }
            if let failure = actions.failure { throw failure }
            try self.traffic.check(tab)
            guard let envelope = raw as? [String: Any] else {
                throw SiteCapabilityProblem("The page did not return an operation result.")
            }
            if let status = envelope["status"] as? Int,
               let stop = CapabilityHTTPStop(
                   status: status, retryAfterMs: CapabilityHTTPStop.delay(envelope["retryAfter"] as? String)
               ) {
                throw stop
            }
            return Self.jsonValue(fromWebKitResult: envelope["value"])
        }
    }

    public func requestHumanHandoff(
        tabId: String,
        message: String
    ) async throws -> String {
        let tab = try engine.workflowTab(tabId)
        if tab.historySession == nil || StoreId.isEphemeralProfile(tab.profile) {
            _ = try await engine.showWindow(tabId: tabId, visible: true, message: message)
            return "transient:\(tabId)"
        }
        return try await engine.requestHandoff(tabId: tabId, message: message).id
    }

    // MARK: - Internal Helpers

    private func waitForCondition(
        _ condition: PageCondition, tabId: String, origin: String, until deadline: ContinuousClock.Instant
    ) async throws -> Bool {
        try await engine.withBusyTab(tabId: tabId) { tab in
            try await condition.wait(in: tab.webView, until: deadline) {
                try self.verifyTabOrigin(tabId: tabId, expectedOrigin: origin)
            }
        }
    }

    private func verifyTabOrigin(tabId: String, expectedOrigin: String) throws {
        let tab = try engine.workflowTab(tabId)
        try traffic.check(tab)
        let currentOrigin = (try? LearnedWorkflow.origin(of: tab.webView.url)) ?? ""
        guard currentOrigin == expectedOrigin else {
            throw SiteCapabilityProblem(
                "Tab '\(tabId)' is on origin '\(currentOrigin)', expected '\(expectedOrigin)'."
            )
        }
    }

    private func performPageAction(tabId: String, actionKind: String, locatorJSON: String, valueText: String) async throws {
        try await engine.withBusyTab(tabId: tabId) { tab in
            try await self.traffic.beforeAction(on: tab)
            let raw: Any?
            do {
                raw = try await tab.webView.callAsyncJavaScript(
                    self.traffic.scoped(Self.uiStepActionJS),
                    arguments: [
                        "actionKind": actionKind,
                        "locatorJSON": locatorJSON,
                        "valueText": valueText,
                    ],
                    in: nil,
                    contentWorld: .page
                )
            } catch {
                // A sibling request can still have reported a refusal before the deadline.
                try self.traffic.check(tab)
                throw error
            }
            try self.traffic.check(tab)
            guard let jsonText = raw as? String,
                  let envelope = try? JSONDecoder().decode(UIStepJSEnvelope.self, from: Data(jsonText.utf8))
            else {
                throw SiteCapabilityProblem("Unexpected JavaScript response during UI step '\(actionKind)'.")
            }
            if !envelope.ok {
                throw SiteCapabilityProblem(envelope.error ?? "UI step '\(actionKind)' failed.")
            }
            self.engine.bumpSnapshotEpochOnScroll(tabId: tabId)
        }
    }

    private func performDOMStep(
        tabId: String,
        actionKind: String,
        locator: SemanticLocator?,
        valueText: String,
        settleMs: Int
    ) async throws {
        let locatorJSON: String
        if let locator, locator.isNonEmpty {
            locatorJSON = try Self.encodeJSONString(locator)
        } else {
            locatorJSON = "null"
        }
        try await performPageAction(tabId: tabId, actionKind: actionKind, locatorJSON: locatorJSON, valueText: valueText)
        let clampedSettle = min(max(settleMs, 150), 5_000)
        if clampedSettle > 0 {
            try await Task.sleep(for: .milliseconds(clampedSettle))
        }
    }

    private func performAttachFilesStep(
        tabId: String,
        origin: String,
        locator: SemanticLocator,
        attachments: [CapabilityAttachment],
        readySelector: String?,
        timeoutMs: Int,
        settleMs: Int
    ) async throws {
        let locatorJSON = try Self.encodeJSONString(locator)
        let filesPayload: [[String: String]] = attachments.map { item in
            [
                "filename": item.filename,
                "mimeType": item.mimeType,
                "dataBase64": item.dataBase64,
            ]
        }
        let filesJSON = try Self.encodeJSONString(filesPayload)

        try await performPageAction(tabId: tabId, actionKind: "attach_files", locatorJSON: locatorJSON, valueText: filesJSON)

        if let selector = readySelector?.trimmingCharacters(in: .whitespacesAndNewlines), !selector.isEmpty {
            let clampedTimeout = min(max(timeoutMs, 200), 30_000)
            let deadline = ContinuousClock.now + .milliseconds(clampedTimeout)
            let condition = PageCondition(
                world: .world(name: Self.isolatedWorldName),
                arguments: ["readySelector": selector, "expectedCount": attachments.count],
                setup: Self.shadowSelectorHelpersJS,
                predicate: Self.waitAttachmentReadyJS
            )
            let ready = try await waitForCondition(condition, tabId: tabId, origin: origin, until: deadline)
            if !ready {
                throw SiteCapabilityProblem(
                    "Timed out after \(clampedTimeout)ms waiting for uploaded media preview to finish."
                )
            }
        }

        let clampedSettle = min(max(settleMs, 0), 5_000)
        if clampedSettle > 0 {
            try await Task.sleep(for: .milliseconds(clampedSettle))
        }
    }

    private static func templateContainsItemPlaceholder(_ raw: String?) -> Bool {
        guard let raw, raw.contains("{{") else { return false }
        var cursor = raw.startIndex
        while cursor < raw.endIndex {
            guard let openRange = raw.range(of: "{{", range: cursor..<raw.endIndex) else { break }
            guard let closeRange = raw.range(of: "}}", range: openRange.upperBound..<raw.endIndex) else { break }
            let key = String(raw[openRange.upperBound..<closeRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "item" {
                return true
            }
            cursor = closeRange.upperBound
        }
        return false
    }

    private static func locatorUsesItemPlaceholder(_ locator: SemanticLocator) -> Bool {
        templateContainsItemPlaceholder(locator.testId)
            || templateContainsItemPlaceholder(locator.elementId)
            || templateContainsItemPlaceholder(locator.cssSelector)
            || templateContainsItemPlaceholder(locator.scopeSelector)
    }

    private static func resolveRepeatGroupItems(
        paramName: String,
        params: [String: JSONValue]
    ) throws -> [String] {
        guard let rawVal = params[paramName] else {
            throw SiteCapabilityProblem("Missing parameter '\(paramName)' for repeat_group UI step.")
        }
        guard case .array(let arr) = rawVal else {
            throw SiteCapabilityProblem("Parameter '\(paramName)' for repeat_group must be a JSON string array.")
        }
        guard (1...25).contains(arr.count) else {
            throw SiteCapabilityProblem("Parameter '\(paramName)' for repeat_group must contain between 1 and 25 items (got \(arr.count)).")
        }
        return try arr.map { elem in
            guard case .string(let s) = elem else {
                throw SiteCapabilityProblem("Parameter '\(paramName)' array for repeat_group must contain only strings.")
            }
            guard s.utf8.count <= 8_192 else {
                throw SiteCapabilityProblem("Item in parameter '\(paramName)' exceeds the 8,192-byte repeat_group ceiling.")
            }
            return s
        }
    }

    private static func resolveMultiClickItems(
        paramName: String,
        params: [String: JSONValue]
    ) throws -> [String] {
        guard let rawVal = params[paramName] else {
            throw SiteCapabilityProblem("Missing parameter '\(paramName)' for multi-item UI click step.")
        }
        let rawTokens: [String]
        switch rawVal {
        case .string(let s):
            rawTokens = s.split(separator: ",", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case .array(let arr):
            rawTokens = try arr.map { elem in
                guard case .string(let s) = elem else {
                    throw SiteCapabilityProblem("Parameter '\(paramName)' array must contain string identifiers.")
                }
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        default:
            throw SiteCapabilityProblem("Parameter '\(paramName)' for multi-item click must be a comma-separated string or string array.")
        }
        guard (1...25).contains(rawTokens.count) else {
            throw SiteCapabilityProblem("Parameter '\(paramName)' must provide between 1 and 25 identifiers (got \(rawTokens.count)).")
        }
        var seen: Set<String> = []
        var items: [String] = []
        for token in rawTokens {
            guard (1...128).contains(token.utf8.count),
                  token.utf8.allSatisfy({
                      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
                  })
            else {
                throw SiteCapabilityProblem(
                    "Invalid identifier '\(token)' in parameter '\(paramName)' for multi-item UI click step."
                )
            }
            if seen.insert(token).inserted {
                items.append(token)
            }
        }
        guard (1...25).contains(items.count) else {
            throw SiteCapabilityProblem("Parameter '\(paramName)' must specify between 1 and 25 unique identifiers (got \(items.count)).")
        }
        return items
    }

    private static func isSafeLocatorIdentifier(_ scalar: String, allowDots: Bool) -> Bool {
        guard (1...128).contains(scalar.utf8.count) else { return false }
        let bytes = Array(scalar.utf8)
        let allowed = bytes.allSatisfy { byte in
            (48...57).contains(byte)
                || (65...90).contains(byte)
                || (97...122).contains(byte)
                || byte == 95
                || byte == 45
                || (allowDots && byte == 46)
        }
        guard allowed else { return false }
        if allowDots {
            if bytes.first == 46 || bytes.last == 46 {
                return false
            }
            for i in 1..<bytes.count where bytes[i] == 46 && bytes[i - 1] == 46 {
                return false
            }
        }
        return true
    }

    private static func resolveLocator(
        _ locator: SemanticLocator,
        params: [String: JSONValue]
    ) throws -> SemanticLocator {
        let needsTestId = locator.testId?.contains("{{") == true
        let needsElementId = locator.elementId?.contains("{{") == true
        let needsCss = locator.cssSelector?.contains("{{") == true
        let needsScope = locator.scopeSelector?.contains("{{") == true
        let needsMatchIndex = locator.matchIndex != nil
        guard needsTestId || needsElementId || needsCss || needsScope || needsMatchIndex else {
            return locator
        }
        let expand: (String, Bool, Bool) throws -> String = { rawSelector, allowDotsAlways, allowDotsInQuotes in
            var expanded = ""
            var cursor = rawSelector.startIndex
            var quoteChar: Character? = nil
            var escaped = false
            while cursor < rawSelector.endIndex {
                if rawSelector[cursor...].hasPrefix("{{") {
                    let nameStart = rawSelector.index(cursor, offsetBy: 2)
                    guard let closeRange = rawSelector.range(of: "}}", range: nameStart..<rawSelector.endIndex) else {
                        throw SiteCapabilityProblem("Unclosed placeholder in SemanticLocator selector.")
                    }
                    let paramKey = String(rawSelector[nameStart..<closeRange.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let allowDots = allowDotsAlways || (allowDotsInQuotes && quoteChar != nil)
                    guard let rawVal = params[paramKey],
                          let scalar = scalarString(from: rawVal)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          Self.isSafeLocatorIdentifier(scalar, allowDots: allowDots)
                    else {
                        throw SiteCapabilityProblem(
                            "Parameter '\(paramKey)' for CSS locator interpolation must be a safe alphanumeric identifier."
                        )
                    }
                    expanded += scalar
                    escaped = false
                    cursor = closeRange.upperBound
                } else {
                    let ch = rawSelector[cursor]
                    if escaped {
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else if let q = quoteChar {
                        if ch == q {
                            quoteChar = nil
                        }
                    } else if ch == "'" || ch == "\"" {
                        quoteChar = ch
                    }
                    expanded.append(ch)
                    cursor = rawSelector.index(after: cursor)
                }
            }
            return expanded
        }
        let resolvedMatchIndex: String?
        if let rawMatchIndex = locator.matchIndex {
            let expandedMatchIndex: String
            if rawMatchIndex == "{{index}}" {
                guard let val = params["index"], let scalar = scalarString(from: val)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    throw SiteCapabilityProblem("Missing repeat_group 'index' for SemanticLocator matchIndex.")
                }
                expandedMatchIndex = scalar
            } else if rawMatchIndex == "{{index1}}" {
                guard let val = params["index1"], let scalar = scalarString(from: val)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    throw SiteCapabilityProblem("Missing repeat_group 'index1' for SemanticLocator matchIndex.")
                }
                expandedMatchIndex = scalar
            } else {
                expandedMatchIndex = rawMatchIndex.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard expandedMatchIndex == "last" || SemanticLocator.isCanonicalMatchOrdinal(expandedMatchIndex) else {
                throw SiteCapabilityProblem("Resolved SemanticLocator matchIndex '\(expandedMatchIndex)' must be 'last' or an integer 0..99.")
            }
            resolvedMatchIndex = expandedMatchIndex
        } else {
            resolvedMatchIndex = nil
        }
        return SemanticLocator(
            testId: try locator.testId.map { try expand($0, true, false) },
            elementId: try locator.elementId.map { try expand($0, false, false) },
            role: locator.role,
            name: locator.name,
            ariaLabel: locator.ariaLabel,
            placeholder: locator.placeholder,
            cssSelector: try locator.cssSelector.map { try expand($0, false, true) },
            scopeSelector: try locator.scopeSelector.map { try expand($0, false, true) },
            matchIndex: resolvedMatchIndex
        )
    }

    private static func matchesEntryPath(_ handle: TabHandle, _ wantedPath: String?) -> Bool {
        guard let wantedPath else { return true }
        guard let url = handle.webView.url else { return false }
        let rawPath = url.path.isEmpty ? "/" : url.path
        if let query = url.query, !query.isEmpty {
            let pathAndQuery = "\(rawPath)?\(query)"
            if pathAndQuery == wantedPath {
                return true
            }
        }
        return !wantedPath.contains("?") && rawPath == wantedPath
    }

    private static func cookieDomainMatches(cookieDomain: String, host: String) -> Bool {
        let cleanHost = host.lowercased()
        let rawDomain = cookieDomain.lowercased()
        let trimmedDomain = rawDomain.hasPrefix(".") ? String(rawDomain.dropFirst()) : rawDomain
        guard !trimmedDomain.isEmpty else { return false }
        if cleanHost == trimmedDomain {
            return true
        }
        return cleanHost.hasSuffix("." + trimmedDomain)
    }

    private static func opaqueCookieSubject(domain: String, name: String, value: String) -> String {
        let loweredDomain = domain.lowercased()
        let canonicalDomain = loweredDomain.hasPrefix(".") ? String(loweredDomain.dropFirst()) : loweredDomain
        let payload = "\(canonicalDomain):\(name):\(value)"
        let digest = SHA256.hash(data: Data(payload.utf8))
        let prefixHex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "cookie_sha256:\(prefixHex)"
    }

    private static func normalizeViewerHandle(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let emailRange = trimmed.range(
            of: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}",
            options: .regularExpression
        ) {
            return String(trimmed[emailRange]).lowercased()
        }

        if let atRange = trimmed.range(of: "@[A-Za-z0-9_.-]{1,64}", options: .regularExpression) {
            return String(trimmed[atRange])
        }

        var candidate = trimmed
        if candidate.hasPrefix("http://") || candidate.hasPrefix("https://"),
           let parsed = URL(string: candidate)
        {
            candidate = parsed.path
        }
        if let qIndex = candidate.firstIndex(of: "?") {
            candidate = String(candidate[..<qIndex])
        }
        if let hIndex = candidate.firstIndex(of: "#") {
            candidate = String(candidate[..<hIndex])
        }

        let isPathLike = trimmed.hasPrefix("/") || trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
        let stripped = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !stripped.isEmpty else { return nil }

        let segments = stripped.split(separator: "/").map(String.init)
        guard var segment = segments.first, !segment.isEmpty else { return nil }
        if (segment == "u" || segment == "user" || segment == "in" || segment == "profile") && segments.count >= 2 {
            segment = segments[1]
        }
        segment = segment.removingPercentEncoding ?? segment

        if isPathLike {
            let reserved: Set<String> = ["login", "signin", "signup", "logout", "explore", "home", "settings", "i", "in", "u", "user", "profile"]
            if reserved.contains(segment.lowercased()) {
                return nil
            }
        }

        guard segment.utf8.count <= 64,
              !segment.contains(where: { $0.isWhitespace })
        else {
            return nil
        }
        return segment.hasPrefix("@") ? segment : "@\(segment)"
    }

    private static let unreservedPathParamChars = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func expandPathTemplate(_ template: String, params: [String: JSONValue]) throws -> String {
        guard template.hasPrefix("/"),
              !template.hasPrefix("//"),
              !template.contains(".."),
              !template.contains("://")
        else {
            throw SiteCapabilityProblem("Invalid UI navigation pathTemplate '\(template)'.")
        }

        var output = ""
        var cursor = template.startIndex
        while cursor < template.endIndex {
            if template[cursor...].hasPrefix("{{") {
                let nameStart = template.index(cursor, offsetBy: 2)
                guard let closeRange = template.range(of: "}}", range: nameStart..<template.endIndex) else {
                    throw SiteCapabilityProblem("Unclosed placeholder in pathTemplate '\(template)'.")
                }
                let paramKey = String(template[nameStart..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let rawVal = params[paramKey], let scalar = scalarString(from: rawVal), !scalar.isEmpty else {
                    throw SiteCapabilityProblem("Missing parameter '\(paramKey)' for pathTemplate '\(template)'.")
                }
                guard let encoded = scalar.addingPercentEncoding(withAllowedCharacters: unreservedPathParamChars) else {
                    throw SiteCapabilityProblem("Unable to URL-encode parameter '\(paramKey)'.")
                }
                output += encoded
                cursor = closeRange.upperBound
            } else {
                output.append(template[cursor])
                cursor = template.index(after: cursor)
            }
        }

        guard output.hasPrefix("/"), !output.hasPrefix("//"), !output.contains("..") else {
            throw SiteCapabilityProblem("Expanded UI path '\(output)' is invalid.")
        }
        return output
    }

    private static func resolveScrollCount(step: CapabilityUIStep, params: [String: JSONValue]) -> Int {
        if let paramName = step.paramName, let val = params[paramName] {
            if let intVal = val.intValue {
                return min(max(Int(clamping: intVal), 1), 50)
            }
            if let strVal = val.stringValue, let parsed = Int(strVal) {
                return min(max(parsed, 1), 50)
            }
        }
        return min(max(step.count ?? 1, 1), 50)
    }

    /// Scrolls needed to load the wanted items beyond those shown on load, at most 50.
    static func resolveItemScrollCount(step: CapabilityUIStep, params: [String: JSONValue]) -> Int {
        guard let perScroll = step.itemsPerScroll, perScroll > 0 else { return 0 }
        let raw = step.paramName.flatMap { params[$0] }
        let wanted = raw?.intValue.map { Int(clamping: $0) } ?? raw?.stringValue.flatMap { Int($0) } ?? 0
        let remaining = min(max(wanted, 0), 10_000) - max(step.itemsOnLoad ?? 0, 0)
        guard remaining > 0 else { return 0 }
        return min((remaining + perScroll - 1) / perScroll, 50)
    }

    private static func resolveFillText(step: CapabilityUIStep, params: [String: JSONValue]) throws -> String {
        if let paramName = step.paramName {
            if let paramVal = params[paramName], let text = scalarString(from: paramVal) {
                return text
            }
            if let fallback = step.value {
                return fallback
            }
            throw SiteCapabilityProblem("Missing parameter '\(paramName)' for UI fill step.")
        }
        if let literal = step.value {
            return literal
        }
        throw SiteCapabilityProblem("UI fill step requires either paramName or value.")
    }

    private static func resolvePressKey(step: CapabilityUIStep, params: [String: JSONValue]) -> String {
        if let paramName = step.paramName,
           let text = params[paramName].flatMap(scalarString(from:)),
           !text.isEmpty
        {
            return text
        }
        if let literal = step.value, !literal.isEmpty {
            return literal
        }
        return "Enter"
    }

    private static func scalarString(from value: JSONValue) -> String? {
        switch value {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return d.isFinite ? String(d) : nil
        case .bool(let b): return b ? "true" : "false"
        case .null, .array, .object: return nil
        }
    }

    private static func encodeJSONString<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        if text.utf8.count <= maxBytes {
            return text
        }
        var result = ""
        result.reserveCapacity(min(text.count, maxBytes))
        var used = 0
        for scalar in text.unicodeScalars {
            let len = scalar.utf8.count
            if used + len > maxBytes {
                break
            }
            result.unicodeScalars.append(scalar)
            used += len
        }
        return result
    }

    private static func toFoundationObject(_ dict: [String: JSONValue]) -> [String: Any] {
        var result: [String: Any] = [:]
        result.reserveCapacity(dict.count)
        for (key, value) in dict {
            result[key] = toFoundationValue(value)
        }
        return result
    }

    private static func toFoundationValue(_ value: JSONValue) -> Any {
        switch value {
        case .null:
            return NSNull()
        case .bool(let b):
            return NSNumber(value: b)
        case .int(let i):
            return NSNumber(value: i)
        case .double(let d):
            return NSNumber(value: d)
        case .string(let s):
            return s
        case .array(let items):
            return items.map(toFoundationValue)
        case .object(let fields):
            return toFoundationObject(fields)
        }
    }

    private static func jsonValue(fromWebKitResult raw: Any?) -> JSONValue {
        guard let raw else {
            return .null
        }
        if raw is NSNull {
            return .null
        }
        if let str = raw as? String {
            return .string(str)
        }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            let doubleVal = num.doubleValue
            if doubleVal.isFinite && doubleVal.rounded() == doubleVal,
               doubleVal >= Double(Int64.min),
               doubleVal <= Double(Int64.max)
            {
                return .int(num.int64Value)
            }
            return .double(doubleVal)
        }
        if let arr = raw as? [Any] {
            return .array(arr.map(jsonValue(fromWebKitResult:)))
        }
        if let dict = raw as? [String: Any] {
            var mapped: [String: JSONValue] = [:]
            mapped.reserveCapacity(dict.count)
            for (k, v) in dict {
                mapped[k] = jsonValue(fromWebKitResult: v)
            }
            return .object(mapped)
        }
        return .string(String(describing: raw))
    }

    // MARK: - JavaScript Payloads

    private static let installOffscreenAnimationPumpJS = """
    if (window.__vaporOffscreenRaf) {
      if (incrementDepth) {
        window.__vaporOffscreenRaf.depth += 1;
      }
      return true;
    }
    const origRAF = window.requestAnimationFrame;
    const origCAF = window.cancelAnimationFrame;
    const pending = new Map();
    const nowTs = () => (typeof performance !== 'undefined' && typeof performance.now === 'function')
      ? performance.now()
      : Date.now();
    const wrappedRAF = function(cb) {
      if (typeof cb !== 'function') return 0;
      if (document.visibilityState !== 'hidden') {
        return origRAF.call(window, cb);
      }
      let fired = false;
      let nativeId = 0;
      const run = (ts) => {
        if (fired) return;
        fired = true;
        const entry = pending.get(nativeId);
        pending.delete(nativeId);
        if (entry && entry.timerId !== null) {
          clearTimeout(entry.timerId);
        }
        cb(typeof ts === 'number' ? ts : nowTs());
      };
      nativeId = origRAF.call(window, run);
      if (fired) {
        return nativeId;
      }
      const timerId = pending.size < 256
        ? setTimeout(() => {
            if (!fired) {
              try { origCAF.call(window, nativeId); } catch (_) {}
              run(nowTs());
            }
          }, 20)
        : null;
      pending.set(nativeId, {
        timerId,
        cancel: () => { fired = true; }
      });
      return nativeId;
    };
    const wrappedCAF = function(id) {
      const entry = pending.get(id);
      if (entry) {
        pending.delete(id);
        entry.cancel();
        if (entry.timerId !== null) clearTimeout(entry.timerId);
      }
      return origCAF.call(window, id);
    };
    window.requestAnimationFrame = wrappedRAF;
    window.cancelAnimationFrame = wrappedCAF;
    window.__vaporOffscreenRaf = { depth: 1, origRAF, origCAF, wrappedRAF, wrappedCAF, pending };
    return true;
    """

    private static let cleanupOffscreenAnimationPumpJS = """
    const state = window.__vaporOffscreenRaf;
    if (!state) return true;
    state.depth -= 1;
    if (state.depth > 0) return true;
    for (const entry of state.pending.values()) {
      if (entry.timerId !== null) clearTimeout(entry.timerId);
    }
    state.pending.clear();
    if (window.requestAnimationFrame === state.wrappedRAF) {
      window.requestAnimationFrame = state.origRAF;
    }
    if (window.cancelAnimationFrame === state.wrappedCAF) {
      window.cancelAnimationFrame = state.origCAF;
    }
    delete window.__vaporOffscreenRaf;
    return true;
    """

    private static let subjectProbeJS = """
    const isVisible = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const style = window.getComputedStyle(el);
      if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
      if (el.hasAttribute('hidden')) return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };

    let signedOut = false;
    if (typeof signedOutSelector === 'string' && signedOutSelector.length > 0) {
      try {
        const nodes = document.querySelectorAll(signedOutSelector);
        for (const node of nodes) {
          if (isVisible(node)) {
            signedOut = true;
            break;
          }
        }
      } catch (_) {}
    }

    let cookieValue = null;
    if (typeof cookieName === 'string' && cookieName.length > 0) {
      const rawCookies = document.cookie || '';
      if (rawCookies.length > 0) {
        const parts = rawCookies.split(';');
        for (const part of parts) {
          const eq = part.indexOf('=');
          if (eq < 0) continue;
          const k = part.slice(0, eq).trim();
          if (k === cookieName) {
            const v = part.slice(eq + 1).trim();
            if (v.length > 0) {
              cookieValue = v;
              break;
            }
          }
        }
      }
    }

    let rawHandle = null;
    if (typeof handleSelector === 'string' && handleSelector.length > 0) {
      try {
        const nodes = Array.from(document.querySelectorAll(handleSelector));
        const el = nodes.find(isVisible) || nodes[0] || null;
        if (el) {
          if (typeof handleAttribute === 'string' && handleAttribute.length > 0) {
            const attrVal = el.getAttribute(handleAttribute);
            if (attrVal && attrVal.trim().length > 0) {
              rawHandle = attrVal.trim();
            }
          } else {
            const textVal = (el.textContent || '').trim();
            if (textVal.length > 0) {
              rawHandle = textVal;
            }
          }
        }
      } catch (_) {}
    }

    let viewerId = null;
    if (viewerIdSelector && viewerIdAttribute && !signedOut) {
      try {
        const nodes = document.querySelectorAll(viewerIdSelector);
        if (nodes.length === 1) {
          const value = nodes[0].getAttribute(viewerIdAttribute);
          if (value && value.length <= 64) viewerId = value;
        }
      } catch (_) {}
    }
    // Some apps keep the account ID only in their own storage. Read one key and take the pattern's capture.
    if (viewerIdStorageKey && viewerIdStoragePattern && !signedOut) {
      try {
        const stored = window.localStorage.getItem(viewerIdStorageKey);
        const match = typeof stored === 'string' && stored.length <= 4096 ? new RegExp(viewerIdStoragePattern).exec(stored) : null;
        if (match && typeof match[1] === 'string' && match[1].length > 0 && match[1].length <= 64) viewerId = match[1];
      } catch (_) {}
    }
    return JSON.stringify({ signedOut, cookieValue, rawHandle, viewerId });
    """

    private static let tryWebMCPJS = """
    const mc = (typeof navigator !== 'undefined' && navigator.modelContext)
      || (typeof document !== 'undefined' && document.modelContext)
      || null;
    if (!mc || typeof mc !== 'object') {
      return JSON.stringify({ found: false });
    }

    let parsedParams = {};
    try {
      parsedParams = paramsJSON ? JSON.parse(paramsJSON) : {};
    } catch (_) {
      parsedParams = {};
    }

    let directTool = null;
    let toolsInspected = false;
    if (mc.tools) {
      toolsInspected = true;
      if (typeof Map === 'function' && mc.tools instanceof Map) {
        directTool = mc.tools.get(toolName) || null;
      } else if (Array.isArray(mc.tools)) {
        directTool = mc.tools.find((item) => item && item.name === toolName) || null;
      } else if (typeof mc.tools === 'object') {
        directTool = Object.prototype.hasOwnProperty.call(mc.tools, toolName) ? mc.tools[toolName] : null;
      }
    } else if (typeof mc.getTools === 'function') {
      try {
        const listed = await mc.getTools();
        if (Array.isArray(listed)) {
          toolsInspected = true;
          directTool = listed.find((item) => item && item.name === toolName) || null;
        }
      } catch (_) {}
    }

    if (directTool) {
      const fn = directTool.execute || directTool.handler || directTool.call;
      if (typeof fn === 'function') {
        try {
          const out = await fn.call(directTool, parsedParams);
          return JSON.stringify({ found: true, value: out === undefined ? null : out });
        } catch (err) {
          return JSON.stringify({ found: true, error: String(err && err.message ? err.message : err) });
        }
      }
    }

    if (toolsInspected && !directTool) {
      return JSON.stringify({ found: false });
    }

    if (typeof mc.hasTool === 'function') {
      try {
        const exists = await mc.hasTool(toolName);
        if (!exists) {
          return JSON.stringify({ found: false });
        }
      } catch (_) {}
    }

    const invoker = typeof mc.callTool === 'function'
      ? mc.callTool
      : (typeof mc.executeTool === 'function' ? mc.executeTool : null);
    if (!invoker) {
      return JSON.stringify({ found: false });
    }

    try {
      const out = await invoker.call(mc, toolName, parsedParams);
      return JSON.stringify({ found: true, value: out === undefined ? null : out });
    } catch (err) {
      const msg = String(err && err.message ? err.message : err);
      const lowered = msg.toLowerCase();
      if (!toolsInspected && (lowered.includes('not found') || lowered.includes('unknown tool') || lowered.includes('no tool'))) {
        return JSON.stringify({ found: false });
      }
      return JSON.stringify({ found: true, error: msg });
    }
    """

    private static let warmFetchJS = """
    if (location.protocol !== 'http:' && location.protocol !== 'https:') {
      return JSON.stringify({ ok: false, error: 'Warm fetch requires an open HTTP or HTTPS document.' });
    }

    let req = null;
    let allowedList = [];
    try {
      req = JSON.parse(requestJSON);
      allowedList = JSON.parse(allowedOriginsJSON || '[]');
    } catch (_) {
      return JSON.stringify({ ok: false, error: 'Invalid warm fetch descriptor.' });
    }

    const allowedSet = new Set(Array.isArray(allowedList) ? allowedList : []);
    if (!allowedSet.has(location.origin)) {
      return JSON.stringify({ ok: false, error: 'The tab changed sites.' });
    }

    if (!req || typeof req.path !== 'string' || !req.path.startsWith('/') || req.path.startsWith('//') || req.path.includes('://')) {
      return JSON.stringify({ ok: false, error: 'Warm fetch path must be relative.' });
    }

    const baseOrigin = (typeof req.origin === 'string' && req.origin.length > 0) ? req.origin : window.location.origin;
    if (!allowedSet.has(baseOrigin)) {
      return JSON.stringify({ ok: false, error: 'Warm fetch target origin is not allowlisted.' });
    }

    let resolved = null;
    try {
      resolved = new URL(req.path, baseOrigin);
    } catch (_) {
      return JSON.stringify({ ok: false, error: 'Malformed warm fetch path.' });
    }
    if (!allowedSet.has(resolved.origin)) {
      return JSON.stringify({ ok: false, error: 'Cross-origin warm fetch outside allowlist is refused.' });
    }

    const readCookieInPage = (wantedName) => {
      const raw = document.cookie || '';
      if (!raw) return null;
      const parts = raw.split(';');
      for (const part of parts) {
        const eq = part.indexOf('=');
        if (eq < 0) continue;
        const k = part.slice(0, eq).trim();
        if (k === wantedName) {
          const v = part.slice(eq + 1).trim();
          try {
            return decodeURIComponent(v);
          } catch (_) {
            return v;
          }
        }
      }
      return null;
    };

    const headers = Object.assign({}, req.headers || {});
    if (Array.isArray(req.cookieMirrors)) {
      for (const mirror of req.cookieMirrors) {
        if (mirror && typeof mirror.cookieName === 'string' && typeof mirror.headerName === 'string') {
          let val = readCookieInPage(mirror.cookieName);
          if (val !== null && mirror.stripQuotes === true && val.length >= 2 && val.startsWith('"') && val.endsWith('"')) {
            val = val.slice(1, -1);
          }
          if (val !== null && val.length > 0) {
            headers[mirror.headerName] = val;
          }
        }
      }
    }

    const method = typeof req.method === 'string' && req.method.length > 0 ? req.method.toUpperCase() : 'GET';
    const isSameOrigin = resolved.origin === window.location.origin;
    const fetchInit = {
      method,
      headers,
      // Abort both the request and body read. A stalled fetch blocks later MCP calls.
      signal: AbortSignal.timeout(15_000),
      credentials: isSameOrigin ? 'same-origin' : 'include',
      redirect: 'follow'
    };
    if (req.body !== null && req.body !== undefined && method !== 'GET' && method !== 'HEAD') {
      fetchInit.body = String(req.body);
    }

    try {
      const res = await fetch(resolved.href, fetchInit);
      if (res.url) {
        const finalUrl = new URL(res.url, baseOrigin);
        if (!allowedSet.has(finalUrl.origin)) {
          return JSON.stringify({ ok: false, error: 'Warm fetch redirected outside allowlisted origins.' });
        }
      }
      const mimeType = (res.headers && typeof res.headers.get === 'function')
        ? (res.headers.get('content-type') || '')
        : '';
      const delay = res.headers?.get('retry-after') || '';
      if (res.status === 429 || res.status === 401 || res.status === 403 ||
          res.status === 408 || res.status >= 500) {
        return JSON.stringify({ok: true, status: res.status, mimeType, body: '',
          retryAfter: delay.length <= 80 ? delay : ''});
      }
      let bodyText = await res.text();
      if (bodyText.startsWith(")]}',")) {
        const nl = bodyText.indexOf('\\n');
        bodyText = nl >= 0 ? bodyText.slice(nl + 1) : bodyText.slice(5);
      } else if (bodyText.startsWith(")]}'\\n")) {
        bodyText = bodyText.slice(5);
      }
      if (bodyText.length > 2097152) {
        bodyText = bodyText.slice(0, 2097152);
      }
      return JSON.stringify({
        ok: true,
        status: typeof res.status === 'number' ? res.status : 0,
        mimeType,
        retryAfter: delay.length <= 80 ? delay : '',
        body: bodyText
      });
    } catch (err) {
      return JSON.stringify({
        ok: false,
        error: String(err && err.message ? err.message : err)
      });
    }
    """

    private static let shadowSelectorHelpersJS = ShadowSelectorScript.splitTopLevel + #"""
    const queryAllPiercing = (selector, baseRoot, observe) => {
      const branches = splitTopLevel(String(selector || ''), ',');
      const syntaxProbe = document.createDocumentFragment();
      const seen = new Set();
      const results = [];
      for (const branch of branches) {
        const parts = splitTopLevel(branch, '>>>');
        if (parts.length === 0) continue;
        for (const part of parts) {
          syntaxProbe.querySelector(part);
        }
        let currentRoots = [baseRoot || document];
        for (let i = 0; i < parts.length; i += 1) {
          const nextMatches = [];
          for (const r of currentRoots) {
            if (!r || typeof r.querySelectorAll !== 'function') continue;
            for (const h of r.querySelectorAll(parts[i])) nextMatches.push(h);
          }
          if (i < parts.length - 1) {
            currentRoots = nextMatches.map((el) => {
              if (el.shadowRoot) observe?.(el.shadowRoot);
              return el.shadowRoot || el;
            });
          } else {
            for (const el of nextMatches) {
              if (!seen.has(el)) {
                seen.add(el);
                results.push(el);
              }
            }
          }
        }
      }
      return results;
    };
    """#

    private static let semanticLocatorJS = shadowSelectorHelpersJS + #"""
    const isVisible = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const style = window.getComputedStyle(el);
      if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
      if (el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true') return false;
      return true;
    };

    const pickBest = (candidates, matchIndex) => {
      if (!candidates?.length) return null;
      if (matchIndex === 'last') {
        for (let i = candidates.length - 1; i >= 0; i--) {
          if (isVisible(candidates[i])) return candidates[i];
        }
        return null;
      }
      if (matchIndex && !/^(?:0|[1-9][0-9]?)$/.test(matchIndex)) return null;
      let remaining = Number(matchIndex || 0);
      for (const el of candidates) {
        if (isVisible(el) && remaining-- === 0) return el;
      }
      // Unindexed locators historically accept a hidden fallback.
      return matchIndex ? null : candidates[0];
    };

    const roleSelectorFor = (role) => {
      switch (role.toLowerCase()) {
        case 'button':
          return 'button, input[type="button"], input[type="submit"], input[type="reset"], [role="button"]';
        case 'textbox':
          return 'textarea, input:not([type]), input[type="text"], input[type="email"], input[type="url"], input[type="tel"], [contenteditable="true"], [role="textbox"]';
        case 'searchbox':
          return 'input[type="search"], [role="searchbox"]';
        case 'link':
          return 'a[href], [role="link"]';
        default:
          return null;
      }
    };

    const resolveInRoot = (loc, root) => {
      const mIdx = (typeof loc.matchIndex === 'string' && loc.matchIndex.length > 0) ? loc.matchIndex : null;
      if (typeof loc.testId === 'string' && loc.testId.length > 0) {
        // Let WebKit filter common identifiers. Keep exact DOM-string matching
        // for arbitrary values without ever interpreting them as CSS.
        const matches = /^[A-Za-z0-9_.:-]+$/.test(loc.testId)
          ? root.querySelectorAll('[data-testid="' + loc.testId + '"]')
          : Array.from(root.querySelectorAll('[data-testid]')).filter(
              (el) => el.getAttribute('data-testid') === loc.testId
            );
        const found = pickBest(matches, mIdx);
        if (found) return found;
      }

      if (typeof loc.elementId === 'string' && loc.elementId.length > 0) {
        const ownerRoot = (typeof root.getRootNode === 'function' ? root.getRootNode() : null) || document;
        const byId = typeof root.getElementById === 'function'
          ? root.getElementById(loc.elementId)
          : (typeof ownerRoot.getElementById === 'function'
            ? ownerRoot.getElementById(loc.elementId)
            : document.getElementById(loc.elementId));
        if (byId && (root === document || root.contains(byId))) {
          const found = pickBest([byId], mIdx);
          if (found) return found;
        }
      }

      if (typeof loc.role === 'string' && loc.role.length > 0) {
        const roleLower = loc.role.trim().toLowerCase();
        const implicitSel = roleSelectorFor(roleLower);
        let pool = [];
        if (implicitSel) {
          pool = Array.from(root.querySelectorAll(implicitSel));
        } else {
          pool = Array.from(root.querySelectorAll('[role]')).filter(
            (el) => (el.getAttribute('role') || '').trim().toLowerCase() === roleLower
          );
        }
        const wantedLabel = String(loc.ariaLabel || loc.name || '').trim().toLowerCase();
        if (wantedLabel.length > 0) {
          const escapedLabel = wantedLabel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
          const wordBoundaryRe = new RegExp('(?:^|\\b|\\s)' + escapedLabel + '(?:$|\\b|\\s)', 'i');
          const exact = pool.filter((el) => {
            const aria = (el.getAttribute('aria-label') || '').trim().toLowerCase();
            const text = (el.innerText || el.textContent || el.value || '').trim().toLowerCase();
            return aria === wantedLabel || text === wantedLabel;
          });
          const partial = exact.length > 0 ? exact : pool.filter((el) => {
            const aria = (el.getAttribute('aria-label') || '').trim().toLowerCase();
            const text = (el.innerText || el.textContent || el.value || '').trim().toLowerCase();
            return wordBoundaryRe.test(aria) || wordBoundaryRe.test(text);
          });
          const found = pickBest(partial, mIdx);
          if (found) return found;
        } else {
          const found = pickBest(pool, mIdx);
          if (found) return found;
        }
      }

      const ariaWanted = String(loc.ariaLabel || loc.name || '').trim();
      if (ariaWanted.length > 0) {
        const allAria = Array.from(root.querySelectorAll('[aria-label]'));
        const exact = allAria.filter((el) => (el.getAttribute('aria-label') || '').trim() === ariaWanted);
        const ci = exact.length > 0 ? exact : allAria.filter(
          (el) => (el.getAttribute('aria-label') || '').trim().toLowerCase() === ariaWanted.toLowerCase()
        );
        const found = pickBest(ci, mIdx);
        if (found) return found;
      }

      if (typeof loc.placeholder === 'string' && loc.placeholder.length > 0) {
        const wantedPh = loc.placeholder.trim();
        const allPh = Array.from(root.querySelectorAll('[placeholder]'));
        const exact = allPh.filter((el) => (el.getAttribute('placeholder') || '').trim() === wantedPh);
        const partial = exact.length > 0 ? exact : allPh.filter(
          (el) => (el.getAttribute('placeholder') || '').toLowerCase().includes(wantedPh.toLowerCase())
        );
        const found = pickBest(partial, mIdx);
        if (found) return found;
      }

      if (typeof loc.cssSelector === 'string' && loc.cssSelector.length > 0) {
        try {
          const found = pickBest(root.querySelectorAll(loc.cssSelector), mIdx);
          if (found) return found;
        } catch (_) {}
      }

      return null;
    };

    const resolveSemanticLocator = (loc, observe) => {
      if (!loc || typeof loc !== 'object') return null;
      if (typeof loc.scopeSelector === 'string' && loc.scopeSelector.trim().length > 0) {
        let scopeRoots = [];
        try {
          scopeRoots = queryAllPiercing(loc.scopeSelector, document, observe);
        } catch (_) {
          return null;
        }
        const visibleRectRoots = scopeRoots.filter((el) => {
          if (!isVisible(el)) return false;
          const rect = el.getBoundingClientRect();
          return rect.width > 0 && rect.height > 0;
        });
        const visibleStyleRoots = visibleRectRoots.length > 0
          ? visibleRectRoots
          : scopeRoots.filter((el) => {
            if (!isVisible(el)) return false;
            const style = window.getComputedStyle(el);
            return style && style.display === 'contents';
          });
        const orderedRoots = visibleStyleRoots.slice().reverse();
        for (const root of orderedRoots) {
          if (root.shadowRoot) {
            observe?.(root.shadowRoot);
            const shadowHit = resolveInRoot(loc, root.shadowRoot);
            if (shadowHit) return shadowHit;
          }
          const hit = resolveInRoot(loc, root);
          if (hit) return hit;
        }
        return null;
      }
      return resolveInRoot(loc, document);
    };

    """#

    private static let uiStepActionJS = WebKitNetworkTap.trackingRequests(semanticLocatorJS + #"""
    let locator = null;
    try {
      locator = (locatorJSON && locatorJSON !== 'null') ? JSON.parse(locatorJSON) : null;
    } catch (_) {
      return JSON.stringify({ ok: false, error: 'Invalid SemanticLocator JSON.' });
    }

    if (actionKind === 'click' || actionKind === 'click_suppress_file_picker') {
      const target = resolveSemanticLocator(locator);
      if (!target) {
        return JSON.stringify({ ok: false, error: 'No element matched SemanticLocator for click.' });
      }
      if (target.disabled || target.getAttribute('aria-disabled') === 'true') {
        return JSON.stringify({ ok: false, error: 'Target element for click is disabled.' });
      }
      if (actionKind === 'click_suppress_file_picker') {
        if (!window.__vaporRestoreFilePicker) {
          const proto = window.HTMLInputElement.prototype;
          const hadOwnClick = Object.prototype.hasOwnProperty.call(proto, 'click');
          const origClick = proto.click;
          const hadOwnShowPicker = Object.prototype.hasOwnProperty.call(proto, 'showPicker');
          const origShowPicker = typeof proto.showPicker === 'function' ? proto.showPicker : null;
          window.__vaporRestoreFilePicker = () => {
            if (window.__vaporFilePickerRestoreTimer) {
              clearTimeout(window.__vaporFilePickerRestoreTimer);
              window.__vaporFilePickerRestoreTimer = null;
            }
            if (hadOwnClick) {
              proto.click = origClick;
            } else {
              delete proto.click;
            }
            if (origShowPicker) {
              if (hadOwnShowPicker) {
                proto.showPicker = origShowPicker;
              } else {
                delete proto.showPicker;
              }
            }
            window.__vaporLastFileInput = null;
            window.__vaporRestoreFilePicker = null;
          };
          proto.click = function() {
            if ((this.type || '').toLowerCase() === 'file') {
              window.__vaporLastFileInput = this;
              return;
            }
            return origClick.call(this);
          };
          if (origShowPicker) {
            proto.showPicker = function() {
              if ((this.type || '').toLowerCase() === 'file') {
                window.__vaporLastFileInput = this;
                return;
              }
              return origShowPicker.call(this);
            };
          }
        }
        window.__vaporLastFileInput = null;
        if (window.__vaporFilePickerRestoreTimer) {
          clearTimeout(window.__vaporFilePickerRestoreTimer);
        }
        window.__vaporFilePickerRestoreTimer = setTimeout(() => {
          if (typeof window.__vaporRestoreFilePicker === 'function') {
            window.__vaporRestoreFilePicker();
          }
        }, 15000);
      }
      if (typeof target.scrollIntoView === 'function') {
        target.scrollIntoView({ block: 'center', inline: 'center' });
      }
      if (typeof target.focus === 'function') {
        target.focus();
      }
      target.click();
      return JSON.stringify({ ok: true });
    }

    if (actionKind === 'fill') {
      const matchedTarget = resolveSemanticLocator(locator);
      if (!matchedTarget) {
        return JSON.stringify({ ok: false, error: 'No element matched SemanticLocator for fill.' });
      }
      let target = matchedTarget;
      const initialTag = target.tagName.toLowerCase();
      if (initialTag !== 'input' && initialTag !== 'textarea' && initialTag !== 'select' && !target.isContentEditable) {
        const nestedEditable = target.querySelector('textarea, input:not([type="hidden"]), [contenteditable="true"]');
        if (nestedEditable) {
          target = nestedEditable;
        }
      }
      if (target.disabled || target.getAttribute('aria-disabled') === 'true') {
        return JSON.stringify({ ok: false, error: 'Target element for fill is disabled.' });
      }
      if (typeof target.scrollIntoView === 'function') {
        target.scrollIntoView({ block: 'center', inline: 'center' });
      }
      if (typeof target.focus === 'function') {
        target.focus();
      }
      const tag = target.tagName.toLowerCase();
      if (tag === 'input' || tag === 'textarea') {
        const prevVal = target.value;
        const proto = tag === 'textarea'
          ? window.HTMLTextAreaElement.prototype
          : window.HTMLInputElement.prototype;
        const descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
        if (descriptor && descriptor.set) {
          descriptor.set.call(target, valueText);
        } else {
          target.value = valueText;
        }
        if (target._valueTracker && typeof target._valueTracker.setValue === 'function') {
          target._valueTracker.setValue(prevVal);
        }
        target.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        target.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
      } else if (tag === 'select') {
        target.value = valueText;
        target.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
      } else if (target.isContentEditable) {
        const normalizeEditable = (raw) => String(raw == null ? '' : raw)
          .replace(/\u00A0/g, ' ')
          .replace(/\r\n/g, '\n')
          .replace(/\r/g, '\n')
          .replace(/[ \t]+/g, ' ')
          .replace(/\n+/g, '\n')
          .trim();
        const wantedNorm = normalizeEditable(valueText);
        let inserted = false;
        // Editors such as Lexical cancel beforeinput and render the text
        // after this script returns. Replacing their DOM would desynchronize them.
        // Keep the event from a capture listener and read it after the
        // command returns, so stopPropagation in the editor cannot hide it.
        let insertEvent = null;
        const noteHandled = event => { insertEvent = event; };
        window.addEventListener('beforeinput', noteHandled, true);
        try {
          const sel = window.getSelection();
          if (sel) {
            sel.selectAllChildren(target);
          }
          if (typeof document.execCommand === 'function') {
            if (wantedNorm.length === 0) {
              inserted = document.execCommand('delete', false);
            } else {
              inserted = document.execCommand('insertText', false, valueText);
            }
          }
        } catch (_) {
          inserted = false;
        }
        window.removeEventListener('beforeinput', noteHandled, true);
        const editorHandled = Boolean(insertEvent && insertEvent.defaultPrevented);
        const currentNorm = normalizeEditable(target.innerText || target.textContent || '');
        const needsFallback = inserted && editorHandled
          ? false
          : wantedNorm.length === 0
            ? currentNorm.length > 0
            : (!inserted || currentNorm !== wantedNorm);
        if (needsFallback) {
          if (typeof InputEvent === 'function') {
            target.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, composed: true, cancelable: true, data: valueText }));
          }
          target.textContent = valueText;
          if (typeof InputEvent === 'function') {
            target.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, data: valueText }));
          } else {
            target.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
          }
        }
      } else {
        return JSON.stringify({ ok: false, error: 'Target element for fill is not editable.' });
      }
      return JSON.stringify({ ok: true });
    }

    if (actionKind === 'press') {
      let target = locator ? resolveSemanticLocator(locator) : null;
      if (target) {
        if (typeof target.scrollIntoView === 'function') {
          target.scrollIntoView({ block: 'center', inline: 'center' });
        }
        if (typeof target.focus === 'function') {
          target.focus();
        }
      } else {
        target = (document.activeElement && document.activeElement !== document.body)
          ? document.activeElement
          : (document.body || document.documentElement);
        while (target && target.shadowRoot && target.shadowRoot.activeElement) {
          target = target.shadowRoot.activeElement;
        }
      }
      if (!target) {
        return JSON.stringify({ ok: false, error: 'No target element available for key press.' });
      }
      const key = (typeof valueText === 'string' && valueText.length > 0) ? valueText : 'Enter';
      const code = key.length === 1 ? ('Key' + key.toUpperCase()) : key;
      const init = { key, code, bubbles: true, composed: true, cancelable: true };
      const kd = new KeyboardEvent('keydown', init);
      const handled = !target.dispatchEvent(kd);
      target.dispatchEvent(new KeyboardEvent('keypress', init));
      target.dispatchEvent(new KeyboardEvent('keyup', init));
      if (key === 'Enter' && !handled && target.form) {
        if (typeof target.form.requestSubmit === 'function') {
          target.form.requestSubmit();
        } else if (typeof target.form.submit === 'function') {
          target.form.submit();
        }
      }
      return JSON.stringify({ ok: true });
    }

    if (actionKind === 'attach_files') {
      const capturedInput = window.__vaporLastFileInput;
      if (typeof window.__vaporRestoreFilePicker === 'function') {
        window.__vaporRestoreFilePicker();
      } else {
        window.__vaporLastFileInput = null;
      }
      let target = null;
      if (capturedInput && capturedInput.tagName && capturedInput.tagName.toLowerCase() === 'input' && (capturedInput.type || '').toLowerCase() === 'file') {
        target = capturedInput;
      }
      if (!target) {
        target = resolveSemanticLocator(locator);
      }
      if (!target) {
        return JSON.stringify({ ok: false, error: 'No file input matched SemanticLocator for attach_files.' });
      }
      if (target.tagName.toLowerCase() !== 'input' || (target.type || '').toLowerCase() !== 'file') {
        const nested = target.querySelector('input[type="file"]');
        if (nested) {
          target = nested;
        } else {
          return JSON.stringify({ ok: false, error: 'Matched element for attach_files is not a file input.' });
        }
      }
      let filesSpec = [];
      try {
        filesSpec = JSON.parse(valueText || '[]');
      } catch (_) {
        return JSON.stringify({ ok: false, error: 'Invalid attachment payload JSON.' });
      }
      if (!Array.isArray(filesSpec) || filesSpec.length === 0) {
        return JSON.stringify({ ok: true });
      }
      try {
        const dt = new DataTransfer();
        for (const spec of filesSpec) {
          const raw = atob(String(spec.dataBase64 || ''));
          const bytes = new Uint8Array(raw.length);
          for (let i = 0; i < raw.length; i += 1) {
            bytes[i] = raw.charCodeAt(i);
          }
          const file = new File([bytes], String(spec.filename || 'upload.bin'), {
            type: String(spec.mimeType || 'application/octet-stream'),
            lastModified: Date.now()
          });
          dt.items.add(file);
        }
        const desc = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'files');
        if (desc && desc.set) {
          desc.set.call(target, dt.files);
        } else {
          target.files = dt.files;
        }
        target.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        target.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
        return JSON.stringify({ ok: true });
      } catch (err) {
        return JSON.stringify({ ok: false, error: String(err && err.message ? err.message : err) });
      }
    }

    return JSON.stringify({ ok: false, error: 'Unsupported UI step kind.' });
    """#)

    private static let hasVisibleSelectorJS = shadowSelectorHelpersJS + #"""
    const isVisible = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const style = window.getComputedStyle(el);
      if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
      if (el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true') return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };
    try {
      const matches = queryAllPiercing(selector, document);
      return JSON.stringify({ ok: true, matched: matches.some(isVisible) });
    } catch (err) {
      return JSON.stringify({
        ok: false,
        matched: false,
        error: String(err && err.message ? err.message : err)
      });
    }
    """#

    private static let waitAttachmentReadyJS = #"""
    const isVisible = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const style = window.getComputedStyle(el);
      if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };
    let matches = [];
    try {
      matches = queryAllPiercing(readySelector, document, observe);
    } catch (_) {
      return false;
    }
    const visibleMatches = matches.filter(isVisible);
    const preview = visibleMatches[visibleMatches.length - 1] || null;
    if (!preview) {
      return false;
    }
    const docOrShadow = (preview.getRootNode && preview.getRootNode()) || document;
    const visibleDialogs = Array.from(docOrShadow.querySelectorAll('dialog[data-testid="dialog"], [role="dialog"]')).filter(isVisible);
    const dialogRoot = preview.closest('dialog[data-testid="dialog"], [role="dialog"]')
      || ((readySelector.includes('dialog') || readySelector.includes('role='))
        ? (visibleDialogs[visibleDialogs.length - 1] || null)
        : null);
    const composerRoot = dialogRoot
      || preview.closest('[data-testid*="composer"], form')
      || preview.parentElement
      || preview;
    const progressBars = Array.from(composerRoot.querySelectorAll('[role="progressbar"]')).filter(isVisible);
    if (progressBars.length > 0) {
      return false;
    }
    if ((preview.tagName === 'BUTTON' || preview.getAttribute('role') === 'button')
      && (preview.disabled || preview.getAttribute('aria-disabled') === 'true')) {
      return false;
    }
    const wantedCount = (typeof expectedCount === 'number' && expectedCount > 0) ? expectedCount : 1;
    const removeButtons = Array.from(composerRoot.querySelectorAll('button[aria-label*="Remove"], [aria-label="Remove media"]')).filter(isVisible);
    if (removeButtons.length > 0 && removeButtons.length < wantedCount) {
      return false;
    }
    if (removeButtons.length === 0 && wantedCount > 1) {
      const mediaPreviews = Array.from(composerRoot.querySelectorAll('img[src^="blob:"], video')).filter(isVisible);
      const observedCount = Math.max(mediaPreviews.length, visibleMatches.length);
      if (observedCount < wantedCount) {
        return false;
      }
    }
    const submitSelector = '[data-testid="tweetButton"], [data-testid="tweetButtonInline"], [data-view-name="share-post"], [data-testid="dm-composer-send-button"]';
    const submitBtn = Array.from((dialogRoot || docOrShadow).querySelectorAll(submitSelector)).find(isVisible);
    if (submitBtn && (submitBtn.disabled || submitBtn.getAttribute('aria-disabled') === 'true')) {
      return false;
    }
    if (dialogRoot) {
      const nextBtn = Array.from(dialogRoot.querySelectorAll('button')).find(
        (b) => /^Next$/i.test((b.innerText || '').trim()) && isVisible(b)
      );
      if (nextBtn && (nextBtn.disabled || nextBtn.getAttribute('aria-disabled') === 'true')) {
        return false;
      }
    }
    return true;
    """#
}

extension WebKitEngine {
    /// Installs passive `NetworkTap` attachment hooks before any tab opens.
    public static func installCapabilityHooks() {
        WebKitNetworkTap.installHook()
    }

    public func opList(domain: String? = nil, archetype: String? = nil) async throws -> [CapabilitySummary] {
        try await SiteCapabilityStore.shared.list(domain: domain, archetype: archetype)
    }

    public func opInspect(id: CapabilityId) async throws -> CapabilityPackage {
        try await SiteCapabilityStore.shared.inspect(id: id)
    }

    public func opTest(
        id: CapabilityId? = nil,
        package: CapabilityPackage? = nil
    ) async throws -> CapabilityGradeReport {
        let target: CapabilityPackage
        if let package {
            target = package
        } else if let id {
            target = try await SiteCapabilityStore.shared.inspect(id: id)
        } else {
            throw SiteCapabilityProblem("Provide either a capability identifier or a capability package to test.")
        }
        return try await Task.detached {
            try SiteCapabilityStore.grade(package: target)
        }.value
    }

    public func opInstall(package: CapabilityPackage) async throws -> CapabilitySummary {
        try await SiteCapabilityStore.shared.install(package: package)
    }

    public func opHealth(profile: String) async throws -> [CapabilityHealth] {
        try await SiteCapabilityStore.shared.health(profile: profile)
    }

    public func opRepair(package: CapabilityPackage, base: String) async throws -> CapabilitySummary {
        try await SiteCapabilityStore.shared.repair(package: package, base: base)
    }

    public func opRestore(id: CapabilityId, base: String) async throws -> CapabilitySummary {
        try await SiteCapabilityStore.shared.restore(id: id, base: base)
    }

    public func opRun(request: CapabilityRunRequest) async throws -> CapabilityReceipt {
        Self.installCapabilityHooks()
        let driver = WebKitCapabilityDriver(engine: self)
        let nowMs = UInt64(max(0, Date().timeIntervalSince1970 * 1000))
        return try await SiteCapabilityStore.shared.run(request: request, driver: driver, nowMs: nowMs)
    }

    public func opPrepare(request: CapabilityPrepareRequest) async throws -> CapabilityReceipt {
        Self.installCapabilityHooks()
        let driver = WebKitCapabilityDriver(engine: self)
        let nowMs = UInt64(max(0, Date().timeIntervalSince1970 * 1000))
        return try await SiteCapabilityStore.shared.prepare(request: request, driver: driver, nowMs: nowMs)
    }

    public func opConfirm(request: CapabilityConfirmRequest) async throws -> CapabilityReceipt {
        Self.installCapabilityHooks()
        let driver = WebKitCapabilityDriver(engine: self)
        return try await SiteCapabilityStore.shared.confirm(request: request, driver: driver, nowMs: nil)
    }

    public func opCapture(request: CapabilityCaptureRequest) async throws -> CapabilityCaptureSnapshot {
        Self.installCapabilityHooks()
        let tab = try workflowTab(request.tabId)
        guard let initialURL = tab.webView.url,
              let initialOrigin = try? LearnedWorkflow.origin(of: initialURL)
        else {
            throw SiteCapabilityProblem("Open an HTTP or HTTPS page in tab '\(request.tabId)' before capturing.")
        }

        if request.interactive {
            let promptMessage = (request.message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? request.message!
                : "Navigate or interact to trigger \(request.capability.rawValue), then choose Return to agent."
            try presentWindow(for: tab, message: promptMessage, resetDefaultIfNil: true, claim: true)
            let outcome = await tab.waitForHandoff()
            if outcome.status != "done" {
                return CapabilityCaptureSnapshot(
                    status: "cancelled",
                    capability: request.capability,
                    profile: tab.profile,
                    origin: initialOrigin,
                    path: initialURL.path.isEmpty ? "/" : initialURL.path,
                    title: tab.webView.title ?? ""
                )
            }
        } else {
            let clampedPages = min(max(request.scrollPages, 0), 20)
            @MainActor func waitForTraffic() async throws {
                let deadline = ContinuousClock.now + .milliseconds(min(max(request.waitMs, 0), 15_000))
                while tab.networkTapExchanges.isEmpty && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            if clampedPages == 0 {
                try await waitForTraffic()
            } else {
                guard tab.inFlightCount == 0, !tab.hasActiveHandoff, !tab.workflowActive else {
                    throw SiteCapabilityProblem("Wait for the current action or sign-in to finish.")
                }
                let collect: @MainActor @Sendable () async throws -> Void = {
                    let traffic = CapabilityPageTraffic()
                    traffic.watch { _ in true }
                    try traffic.bind(origin: initialOrigin, to: tab)
                    for _ in 0..<clampedPages {
                        try await traffic.beforeAction(on: tab)
                        _ = try await self.scroll(
                            request: ScrollRequest(tabId: request.tabId, pages: 1.3, count: 1, settleMs: 500),
                            expectedOrigin: initialOrigin
                        )
                        try traffic.check(tab)
                    }
                    try await waitForTraffic()
                    try traffic.check(tab)
                }
                if StoreId.isEphemeralProfile(tab.profile) {
                    try await tab.ephemeralCapturePacing.scroll(collect)
                } else {
                    try await SiteCapabilityStore.shared.withCaptureScroll(
                        profile: tab.profile, origin: initialOrigin, capability: request.capability, scroll: collect
                    )
                }
            }
        }

        let liveTab = try workflowTab(request.tabId)
        guard let liveURL = liveTab.webView.url,
              let liveOrigin = try? LearnedWorkflow.origin(of: liveURL)
        else {
            throw SiteCapabilityProblem("Tab '\(request.tabId)' navigated away from an HTTP or HTTPS page.")
        }
        let pathOnly = liveURL.path.isEmpty ? "/" : liveURL.path
        let pageTitle = liveTab.webView.title ?? ""

        let domHint: CapabilityCaptureDOMHint = await withBusyTabOrFallback(tabId: request.tabId) { activeTab in
            let domRaw = try? await activeTab.webView.callAsyncJavaScript(
                Self.captureDomHintsJS,
                arguments: [:],
                in: nil,
                contentWorld: .world(name: WebKitCapabilityDriver.isolatedWorldName)
            )
            let wpRaw = try? await activeTab.webView.callAsyncJavaScript(
                Self.captureWebpackGlobalsJS,
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            var hasTables = false
            var tableHeaders: [String] = []
            var articleCount = 0
            var articleSelector: String? = nil
            if let text = domRaw as? String,
               let obj = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)).objectValue
            {
                hasTables = obj["hasTables"]?.boolValue ?? false
                tableHeaders = obj["tableHeaders"]?.arrayValue?.compactMap(\.stringValue) ?? []
                articleCount = Int(obj["articleCount"]?.intValue ?? 0)
                articleSelector = obj["articleSelector"]?.stringValue
            }
            let webpackGlobals = (wpRaw as? [String]) ?? []
            return CapabilityCaptureDOMHint(
                hasTables: hasTables,
                tableHeaders: tableHeaders,
                articleCount: articleCount,
                articleSelector: articleSelector,
                webpackGlobals: webpackGlobals
            )
        }

        let eligibleExchanges = liveTab.networkTapExchanges.filter { ex in
            guard let exURL = URL(string: ex.url) else { return false }
            return WebKitNetworkTap.isSameSiteOrLoopback(pageURL: liveURL, exchangeURL: exURL)
        }
        let rawSnapshot = CapabilityCaptureSnapshot(
            status: "captured",
            capability: request.capability,
            profile: liveTab.profile,
            origin: liveOrigin,
            path: pathOnly,
            title: pageTitle,
            exchanges: eligibleExchanges,
            domHint: domHint
        )
        return SiteCapabilityCompiler.scrub(snapshot: rawSnapshot)
    }

    private func withBusyTabOrFallback(
        tabId: String,
        body: @MainActor (TabHandle) async -> CapabilityCaptureDOMHint
    ) async -> CapabilityCaptureDOMHint {
        do {
            return try await withBusyTab(tabId: tabId) { tab in
                await body(tab)
            }
        } catch {
            return CapabilityCaptureDOMHint()
        }
    }

    private static let captureDomHintsJS = """
    const grid = document.querySelector('table, [role="table"], [role="grid"]');
    let tableHeaders = [];
    if (grid) {
      let hc = Array.from(grid.querySelectorAll('thead th, [role="columnheader"]'));
      if (hc.length === 0) {
        const firstRow = grid.querySelector('tr');
        if (firstRow) hc = Array.from(firstRow.querySelectorAll('th, td'));
      }
      tableHeaders = hc.slice(0, 16).map((c) => (c.innerText || c.textContent || '').trim()).filter(Boolean);
    }
    const candidates = ['article[data-testid="tweet"]', 'article', '[role="article"]'];
    let articleCount = 0;
    let articleSelector = null;
    for (const sel of candidates) {
      const count = document.querySelectorAll(sel).length;
      if (count > articleCount) {
        articleCount = count;
        articleSelector = sel;
      }
    }
    return JSON.stringify({
      hasTables: Boolean(grid),
      tableHeaders,
      articleCount,
      articleSelector
    });
    """

    private static let captureWebpackGlobalsJS = """
    try {
      return Object.keys(window).filter((k) => /^webpackChunk/i.test(k)).slice(0, 8);
    } catch (_) {
      return [];
    }
    """
}
