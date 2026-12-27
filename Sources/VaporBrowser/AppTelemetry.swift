// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import Foundation
import MetricKit
import Security
import VaporBrowserCore

/// Telemetry wiring for this executable: build gates, the CLI notice, and the daemon's sender.
enum AppTelemetry {
    /// Developer ID team that signs vaportown releases.
    static let releaseTeamIdentifier = "8AAP53VTW3"
    /// Written into Info.plist by `scripts/bundle-app.sh` only inside the vaportown release workflow.
    static let officialReleaseKey = "VaporOfficialRelease"

    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// An official release: an optimized build from the vaportown release workflow, signed by the
    /// vaportown Developer ID. Source builds, forks, and ad-hoc signed bundles never send.
    static let isOfficialBuild: Bool = {
        guard !isDebugBuild, Bundle.main.object(forInfoDictionaryKey: officialReleaseKey) as? Bool == true else {
            return false
        }
        return runningCodeIsSignedByReleaseTeam()
    }()

    /// Validates this process's own signature against a Developer ID requirement for the release
    /// team. The kernel has already checked the pages it runs, so this is cheap.
    static func runningCodeIsSignedByReleaseTeam() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(releaseTeamIdentifier)\""
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            return false
        }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// `defaults write town.vapor DisableTelemetry -bool true`, or the same key in a configuration profile.
    static var managedDisable: Bool {
        guard let value = CFPreferencesCopyAppValue("DisableTelemetry" as CFString, "town.vapor" as CFString) else {
            return false
        }
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String { return TelemetryPolicy.isTruthy(string) }
        return false
    }

    static var installMethod: TelemetryInstallMethod {
        let bundleURL = Bundle.main.bundleURL
        return TelemetryInstallMethod.detect(
            bundlePath: bundleURL.path,
            isAppBundle: bundleURL.pathExtension == "app",
            isOfficialBuild: isOfficialBuild
        )
    }

    static let recorder: TelemetryRecorder = {
        let env = ProcessInfo.processInfo.environment
        let environment = TelemetryEnvironment(
            variables: env,
            isOfficialBuild: isOfficialBuild,
            isDebugBuild: isDebugBuild,
            // The recorder reads the live preference below, including between batches.
            managedDisable: false
        )
        let context = TelemetryContext(
            appVersion: VaporBrowserVersion.current,
            build: VaporBrowserVersion.buildNumber,
            channel: isOfficialBuild ? "stable" : "dev",
            osVersion: TelemetryContext.osVersionString(ProcessInfo.processInfo.operatingSystemVersion),
            arch: TelemetryContext.currentArch,
            installMethod: installMethod
        )
        return TelemetryRecorder(
            consentStore: TelemetryConsentStore(fileURL: TelemetryConsentStore.defaultFileURL(env: env)),
            paths: .default(env: env),
            environment: environment,
            context: context,
            managedDisable: { AppTelemetry.managedDisable },
            debugSink: { line in
                FileHandle.standardError.write(Data("[vapor-browser telemetry] \(line)\n".utf8))
            }
        )
    }()

    // MARK: CLI

    /// Prints the one-time notice to stderr on the first run in a terminal.
    static func showCLINoticeIfNeeded() {
        let interactive = isatty(STDIN_FILENO) != 0 && isatty(STDERR_FILENO) != 0
        recorder.showNoticeIfNeeded(interactive: interactive) {
            let text = TelemetryPolicy.noticeLines.joined(separator: "\n")
            FileHandle.standardError.write(Data("\n\(text)\n\n".utf8))
        }
    }

    /// Records `command_run` (and `feature_used` when the command is one of the tracked features).
    /// Only the subcommand name and flag names are inspected; argument values never are.
    static func recordCommand(_ subcommand: String, arguments: [String], exitCode: Int32, started: Date) {
        let (name, properties) = TelemetryEvents.commandRun(
            command: subcommand, exitCode: exitCode, seconds: Date().timeIntervalSince(started)
        )
        recorder.record(name, properties)
        if exitCode == 0, let feature = TelemetryFeature.forCommand(subcommand, arguments: arguments) {
            let (featureName, featureProperties) = TelemetryEvents.featureUsed(feature)
            recorder.record(featureName, featureProperties)
        }
    }

    // Only history-backed requests reach this callback. Private and workflow tabs
    // have no durable receipt. No instruction, URL, tab, profile, or owner crosses it.
    private static let handoffs = DispatchQueue(label: "town.vapor.browser.telemetry.handoffs", qos: .utility)

    static func recordHandoff(_ status: HistoryHandoffStatus) {
        guard let feature = TelemetryFeature.handoff(status),
              let write = recorder.prepareFeature(feature) else { return }
        handoffs.async(execute: write)
    }

    // MARK: Daemon

    @MainActor private static var flushTimer: Timer?
    @MainActor private static var crashCollector: AnyObject?

    /// Starts the long-running process's part (the service or the desktop window): version
    /// bookkeeping, crash collection, and a sender that runs shortly after start and then hourly.
    @MainActor
    static func startDaemon() {
        recorder.noteRunningVersion(VaporBrowserVersion.current, fallbackMethod: installMethod)
        recorder.recordDailyActive()
        crashCollector = CrashCollector.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { flushSoon() }
        flushTimer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            recorder.recordDailyActive()
            flushSoon()
        }
    }

    static func flushSoon() {
        Task.detached(priority: .utility) {
            let uploader = TelemetryUploader()
            await uploader.refreshRemoteConfig(recorder)
            await uploader.flush(recorder)
        }
    }

    // MARK: Desktop app

    /// The first time the desktop window is shown, a notice stays under the address field until
    /// the person dismisses it or keeps the window in front for 10 seconds; only then is it
    /// recorded as seen. An offscreen window never counts.
    @MainActor
    static func showDesktopNoticeIfNeeded(display: (String, @escaping @MainActor () -> Void) -> Void) {
        if recorder.noticeNeeded(interactive: true) {
            display(TelemetryPolicy.noticeShort) { recorder.markNoticeSeen() }
        }
        if recorder.currentState().records {
            let (name, properties) = TelemetryEvents.featureUsed(.desktopBrowser)
            recorder.record(name, properties)
        }
    }
}

// MARK: - Crash reports from MetricKit

/// MetricKit delivers the previous run's crash diagnostics after a later launch. Each crash is
/// reduced to a scrubbed `$exception` (module names and offsets, no paths or symbols) and spooled.
final class CrashCollector: NSObject, MXMetricManagerSubscriber {
    static func start() -> AnyObject {
        #if canImport(MetricKit, _version: 369)
        if #available(macOS 27.0, *) {
            let task = Task.detached(priority: .utility) {
                let manager = MetricManager()
                for await report in manager.diagnosticReports {
                    if case .crash(let crash) = report.result {
                        record(fromDiagnostic: crash, appVersion: report.environment.applicationVersion,
                               occurredAt: report.timeRange.end)
                    }
                }
            }
            return TaskHolder(task)
        }
        #endif
        let collector = CrashCollector()
        MXMetricManager.shared.add(collector)
        return collector
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] {
                Self.record(fromLegacy: crash, occurredAt: payload.timeStampEnd)
            }
        }
    }

    static func record(_ input: CrashReportInput) {
        AppTelemetry.recorder.recordCrash(input)
    }

    static func record(fromLegacy crash: MXCrashDiagnostic, occurredAt: Date) {
        var input = CrashReportInput(
            appVersion: crash.applicationVersion,
            exceptionType: crash.exceptionType?.intValue,
            exceptionCode: crash.exceptionCode?.intValue,
            signal: crash.signal?.intValue,
            occurredAt: occurredAt,
            frames: legacyFrames(crash.callStackTree.jsonRepresentation())
        )
        if let reason = crash.exceptionReason {
            input.objcExceptionName = reason.exceptionName
            input.objcExceptionFormat = reason.formatString
        }
        record(input)
    }

    /// The attributed (crashed) thread's frames, innermost first, from MetricKit's JSON.
    static func legacyFrames(_ json: Data) -> [CrashReportInput.Frame] {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let threads = root["callStackTree"].flatMap({ $0 as? [String: Any] })?["callStacks"] as? [[String: Any]]
                ?? root["callStacks"] as? [[String: Any]]
        else {
            return []
        }
        let thread = threads.first { ($0["threadAttributed"] as? Bool) == true } ?? threads.first
        var frames: [CrashReportInput.Frame] = []
        var level = thread?["callStackRootFrames"] as? [[String: Any]] ?? []
        while let frame = level.first, frames.count < CrashReportBuilder.maxFrames {
            frames.append(CrashReportInput.Frame(
                module: frame["binaryName"] as? String,
                offset: (frame["offsetIntoBinaryTextSegment"] as? NSNumber)?.uint64Value
            ))
            level = frame["subFrames"] as? [[String: Any]] ?? []
        }
        return frames
    }

    #if canImport(MetricKit, _version: 369)
    @available(macOS 27.0, *)
    static func record(fromDiagnostic crash: CrashDiagnostic, appVersion: String, occurredAt: Date) {
        var frames: [CrashReportInput.Frame] = []
        let tree = crash.callStackTree
        let thread = tree.callStackThreads.first { $0.threadAttributed == true } ?? tree.callStackThreads.first
        var level = thread?.rootFrames.first
        while let frame = level, frames.count < CrashReportBuilder.maxFrames {
            frames.append(CrashReportInput.Frame(module: frame.binaryName(from: tree), offset: frame.offsetIntoBinaryTextSegment))
            level = frame.subFrames.first
        }
        record(CrashReportInput(
            appVersion: appVersion,
            exceptionType: crash.exceptionType,
            exceptionCode: crash.exceptionCode.map { Int(truncatingIfNeeded: $0) },
            signal: crash.signal,
            objcExceptionName: crash.exceptionReason?.exceptionName,
            objcExceptionFormat: crash.exceptionReason?.formatString,
            occurredAt: occurredAt,
            frames: frames
        ))
    }
    #endif
}

private final class TaskHolder {
    let task: Task<Void, Never>
    init(_ task: Task<Void, Never>) { self.task = task }
    deinit { task.cancel() }
}
