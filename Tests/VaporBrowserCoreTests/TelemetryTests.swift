// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

final class TelemetryConsentTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("telemetry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testDefaultPathHonoursXDGConfigHomeAndFallsBackToDotConfig() {
        XCTAssertEqual(TelemetryConsentStore.defaultFileURL(env: ["XDG_CONFIG_HOME": "/x/cfg", "HOME": "/h"]).path,
                       "/x/cfg/vapor/telemetry.json")
        XCTAssertEqual(TelemetryConsentStore.defaultFileURL(env: ["HOME": "/h"]).path, "/h/.config/vapor/telemetry.json")
        // A relative XDG value is ignored, as the XDG spec requires.
        XCTAssertEqual(TelemetryConsentStore.defaultFileURL(env: ["XDG_CONFIG_HOME": "rel", "HOME": "/h"]).path,
                       "/h/.config/vapor/telemetry.json")
    }

    func testMissingFileIsCreatedOnWithFreshIdentityAndPrivateMode() throws {
        let store = TelemetryConsentStore(fileURL: dir.appendingPathComponent("vapor/telemetry.json"))
        XCTAssertNil(store.load())
        let consent = try XCTUnwrap(store.loadOrCreate())
        XCTAssertTrue(consent.enabled)
        XCTAssertNil(consent.noticeShownAt)
        XCTAssertNotNil(UUID(uuidString: consent.installId))
        XCTAssertEqual(consent.salt.count, 64)
        let mode = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try store.loadOrCreate(), consent, "a second call reads the same file")
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any]
        XCTAssertEqual(raw?["schema"] as? Int, 1)
        XCTAssertTrue(raw?["notice_shown_at"] is NSNull)
    }

    func testDisableEnableResetFollowTheSharedSemantics() throws {
        let store = TelemetryConsentStore(fileURL: dir.appendingPathComponent("telemetry.json"))
        let first = try XCTUnwrap(store.loadOrCreate())
        let disabled = try store.disable()
        XCTAssertFalse(disabled.enabled)
        XCTAssertEqual(disabled.installId, first.installId, "disable keeps the identity")
        let enabled = try store.enable()
        XCTAssertTrue(enabled.enabled)
        XCTAssertNotEqual(enabled.installId, first.installId, "enable creates a new identity")
        XCTAssertNotEqual(enabled.salt, first.salt)
        _ = try store.disable()
        let reset = try store.reset()
        XCTAssertFalse(reset.enabled, "reset keeps the on or off choice")
        XCTAssertNotEqual(reset.installId, enabled.installId)
    }

    func testNoticeTimestampIsKeptAndUnknownKeysSurvive() throws {
        let store = TelemetryConsentStore(fileURL: dir.appendingPathComponent("telemetry.json"))
        let json = #"{"schema":1,"enabled":true,"install_id":"abc","salt":"00","notice_shown_at":null,"updated_at":"x","other_client":{"k":1}}"#
        try Data(json.utf8).write(to: store.fileURL)
        let shown = try store.markNoticeShown(now: Date(timeIntervalSince1970: 1_000))
        let again = try store.markNoticeShown(now: Date(timeIntervalSince1970: 9_000))
        XCTAssertEqual(shown.noticeShownAt, again.noticeShownAt)
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any]
        XCTAssertNotNil(raw?["other_client"], "keys written by another Vapor client are kept")
        XCTAssertEqual(raw?["install_id"] as? String, "abc")
    }

    func testUnreadableFileMeansOffAndIsOnlyReplacedByEnable() throws {
        let store = TelemetryConsentStore(fileURL: dir.appendingPathComponent("telemetry.json"))
        try Data("not json".utf8).write(to: store.fileURL)
        XCTAssertEqual(store.read(), .unreadable)
        XCTAssertNil(try store.loadOrCreate(), "an unreadable file is not overwritten")
        XCTAssertThrowsError(try store.markNoticeShown())
        XCTAssertThrowsError(try store.disable())
        XCTAssertEqual(try String(contentsOf: store.fileURL, encoding: .utf8), "not json")
        let environment = TelemetryEnvironment(variables: [:], isOfficialBuild: true, isDebugBuild: false, managedDisable: false)
        XCTAssertEqual(TelemetryPolicy.state(file: store.read(), environment: environment), .off([.unreadableFile]))
        let enabled = try store.enable()
        XCTAssertEqual(store.read(), .valid(enabled))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.lockURL.path), "writers hold telemetry.lock")

        try Data(#"{"enabled":true}"#.utf8).write(to: store.fileURL)
        XCTAssertEqual(store.read(), .unreadable, "a file without install_id and salt is unreadable too")
    }
}

final class TelemetryPolicyTests: XCTestCase {
    private let shown = TelemetryConsent(enabled: true, installId: "i", salt: "s", noticeShownAt: "2026-12-09T00:00:00Z", updatedAt: "")

    private func env(_ vars: [String: String] = [:], official: Bool = true, debug: Bool = false, managed: Bool = false,
                     remote: Bool = true) -> TelemetryEnvironment {
        TelemetryEnvironment(variables: vars, isOfficialBuild: official, isDebugBuild: debug, managedDisable: managed, remoteEnabled: remote)
    }

    func testOfficialBuildWithNoticeShownIsOn() {
        XCTAssertEqual(TelemetryPolicy.state(consent: shown, environment: env()), .on)
    }

    // spec[verify telemetry.consent.overrides+2]
    // spec[verify telemetry.consent.debug-local]
    func testAllConsentAndOverrideCombinationsForSending() {
        var disabled = shown
        disabled.enabled = false
        var unseen = shown
        unseen.noticeShownAt = nil
        let files: [TelemetryConsentFile] = [.missing, .unreadable, .valid(disabled), .valid(unseen), .valid(shown)]
        let flags = ["CI", "DO_NOT_TRACK", "VAPOR_TELEMETRY_DISABLED", "VAPOR_TELEMETRY_DEBUG"]
        // Four process flags, two build conditions, managed policy, and remote policy.
        for mask in 0..<256 {
            var variables: [String: String] = [:]
            for (bit, flag) in flags.enumerated() where mask & (1 << bit) != 0 { variables[flag] = "1" }
            let environment = env(variables, official: mask & 16 == 0, debug: mask & 32 != 0,
                                  managed: mask & 64 != 0, remote: mask & 128 == 0)
            for file in files {
                XCTAssertEqual(TelemetryPolicy.state(file: file, environment: environment).sends,
                               mask == 0 && file == .valid(shown), "mask \(mask)")
            }
        }
    }

    func testEveryOverrideTurnsTelemetryOff() {
        let cases: [(TelemetryEnvironment, TelemetryOffReason)] = [
            (env(["VAPOR_TELEMETRY_DISABLED": "1"]), .environmentVariable),
            (env(["DO_NOT_TRACK": "1"]), .doNotTrack),
            (env(["DO_NOT_TRACK": "yes"]), .doNotTrack),
            (env(["CI": ""]), .continuousIntegration),
            (env(["CI": "true"]), .continuousIntegration),
            (env(debug: true), .developmentBuild),
            (env(official: false), .unofficialBuild),
            (env(managed: true), .managedPreference),
            (env(remote: false), .remoteSwitch),
        ]
        for (environment, reason) in cases {
            guard case .off(let reasons) = TelemetryPolicy.state(consent: shown, environment: environment) else {
                return XCTFail("expected off for \(reason)")
            }
            XCTAssertTrue(reasons.contains(reason), "\(reason)")
        }
    }

    func testFalseyDoNotTrackValuesDoNotDisable() {
        XCTAssertEqual(TelemetryPolicy.state(consent: shown, environment: env(["DO_NOT_TRACK": "0"])), .on)
        XCTAssertEqual(TelemetryPolicy.state(consent: shown, environment: env(["DO_NOT_TRACK": "false"])), .on)
        XCTAssertEqual(TelemetryPolicy.state(consent: shown, environment: env(["VAPOR_TELEMETRY_DISABLED": ""])), .on)
    }

    func testFileDisableWinsAndIsListedFirst() {
        var off = shown
        off.enabled = false
        XCTAssertEqual(TelemetryPolicy.state(consent: off, environment: env(["CI": "1"])), .off([.disabledInFile, .continuousIntegration]))
    }

    func testNothingIsRecordedBeforeTheNotice() {
        var unseen = shown
        unseen.noticeShownAt = nil
        XCTAssertEqual(TelemetryPolicy.state(consent: unseen, environment: env()), .awaitingNotice)
        XCTAssertEqual(TelemetryPolicy.state(consent: nil, environment: env()), .awaitingNotice)
        XCTAssertFalse(TelemetryState.awaitingNotice.records)
    }

    func testNoticeShowsOnlyInteractivelyAndOnlyWhenTelemetryWouldBeOn() {
        var unseen = shown
        unseen.noticeShownAt = nil
        XCTAssertTrue(TelemetryPolicy.shouldShowNotice(consent: unseen, environment: env(), interactive: true))
        XCTAssertFalse(TelemetryPolicy.shouldShowNotice(consent: unseen, environment: env(), interactive: false))
        XCTAssertFalse(TelemetryPolicy.shouldShowNotice(consent: unseen, environment: env(["CI": "1"]), interactive: true),
                       "an overridden run must not use up the notice")
        XCTAssertFalse(TelemetryPolicy.shouldShowNotice(consent: unseen, environment: env(official: false), interactive: true))
        XCTAssertFalse(TelemetryPolicy.shouldShowNotice(consent: shown, environment: env(), interactive: true))
    }

    func testDebugPrintsFromDevelopmentBuildsButNeverSendsOrBypassesOptOuts() {
        let debug = ["VAPOR_TELEMETRY_DEBUG": "1"]
        XCTAssertEqual(TelemetryPolicy.state(consent: shown, environment: env(debug, official: false, debug: true)), .debugPrint)
        XCTAssertEqual(TelemetryPolicy.state(consent: shown, environment: env(debug)), .debugPrint)
        XCTAssertFalse(TelemetryState.debugPrint.sends)
        XCTAssertEqual(TelemetryPolicy.state(consent: shown, environment: env(debug.merging(["DO_NOT_TRACK": "1"]) { $1 })),
                       .off([.doNotTrack]))
    }
}

final class TelemetryAllowlistTests: XCTestCase {
    private let context = TelemetryContext(appVersion: "0.7.1", build: "15", channel: "stable", osVersion: "27.2",
                                           arch: "aarch64", installMethod: .script)

    private func event(_ pair: (String, [String: JSONValue])) -> TelemetryEvent {
        TelemetryEvents.make(pair.0, pair.1, context: context, distinctId: "id", now: Date())
    }

    func testEveryBuiltEventConforms() {
        var built: [TelemetryEvent] = [event(("install_first_run", [:])), event(("app_daily_active", [:]))]
        for command in TelemetryCommand.names {
            for code: Int32 in [0, 1, 2] {
                built.append(event(TelemetryEvents.commandRun(command: command, exitCode: code, seconds: 3)))
            }
        }
        built += TelemetryFeature.allCases.map { event(TelemetryEvents.featureUsed($0)) }
        built += TelemetryUpdateResult.allCases.map { event(TelemetryEvents.updateChecked($0)) }
        built.append(event(TelemetryEvents.updateApplied(from: "0.7.0", to: "0.7.1", method: .sparkle)))
        built.append(event(("$exception", CrashReportBuilder.exceptionProperties(CrashReportInput(appVersion: "0.7.1", signal: 11, frames: [])))))
        for item in built {
            XCTAssertTrue(TelemetryAllowlist.conforms(item), "\(item.event) \(item.properties)")
            XCTAssertEqual(item.properties["app"], .string("vapor-browser"))
            XCTAssertEqual(item.properties["$process_person_profile"], .bool(false))
        }
    }

    func testUnknownEventsPropertiesAndValuesAreRejected() {
        XCTAssertFalse(TelemetryAllowlist.conforms(event(("page_opened", [:]))))
        XCTAssertFalse(TelemetryAllowlist.conforms(event(("feature_used", ["feature": .string("typed: hunter2")]))))
        XCTAssertFalse(TelemetryAllowlist.conforms(event(("command_run", ["url": .string("https://example.com")]))))
        XCTAssertFalse(TelemetryAllowlist.conforms(event(("update_applied", ["from_version": .string("/Users/x"), "to_version": .string("1.0"), "method": .string("sparkle")]))))
        var missingCommon = event(("app_daily_active", [:]))
        missingCommon.properties["os"] = nil
        XCTAssertFalse(TelemetryAllowlist.conforms(missingCommon))
    }

    func testCommandNamesNeverCarryArgumentText() {
        XCTAssertEqual(TelemetryCommand.name(for: "open"), "open")
        XCTAssertEqual(TelemetryCommand.name(for: "https://bank.example/login"), "other")
        XCTAssertEqual(TelemetryCommand.name(for: "opne"), "other")
        let (_, properties) = TelemetryEvents.commandRun(command: "type", exitCode: 0, seconds: 0.2)
        XCTAssertEqual(Set(properties.keys), ["command", "exit_class", "duration_bucket"])
        XCTAssertEqual(properties["duration_bucket"], .string("<1s"))
    }

    func testFeaturesDependOnSubcommandsAndFlagNamesOnly() {
        XCTAssertEqual(TelemetryFeature.forCommand("history", arguments: ["search", "my secret query"]), .historySearch)
        XCTAssertEqual(TelemetryFeature.forCommand("show", arguments: ["tab_1", "--message", "code"]), .loginHandoff)
        XCTAssertNil(TelemetryFeature.forCommand("show", arguments: ["--hide"]))
        XCTAssertNil(TelemetryFeature.forCommand("type", arguments: ["tab_1", "@e1", "password"]))
        XCTAssertEqual(TelemetryExitClass.from(exitCode: 2), .userError)
        XCTAssertEqual(TelemetryDurationBucket.bucket(seconds: 61), ">60s")
    }

    func testInstallMethodDetection() {
        XCTAssertEqual(TelemetryInstallMethod.detect(bundlePath: "/opt/homebrew/Caskroom/x/VaporBrowser.app", isAppBundle: true, isOfficialBuild: true), .brew)
        for path in ["/Applications/VaporBrowser.app", "/Users/test/Downloads/VaporBrowser.app", "/opt/homebrew/VaporBrowser.app"] {
            XCTAssertEqual(TelemetryInstallMethod.detect(bundlePath: path, isAppBundle: true, isOfficialBuild: true), .unknown)
        }
        XCTAssertEqual(TelemetryInstallMethod.detect(bundlePath: "/Applications/Vapor.app/Contents/Helpers/VaporBrowser.app", isAppBundle: true, isOfficialBuild: true), .unknown)
        XCTAssertEqual(TelemetryInstallMethod.detect(bundlePath: "/src/.build/debug", isAppBundle: false, isOfficialBuild: false), .source)
    }
}

final class TelemetryScrubberTests: XCTestCase {
    func testScrubsPersonalDataAndSecrets() {
        let input = """
        open /Users/alice/Library/x.db for bob@example.com /home/carol/.ssh \
        Authorization: Bearer abc.def-123 sk-live_ABCDEFGHIJKL token=xyz password=hunter2 \
        eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl AKIAABCDEFGHIJKLMNOP \
        https://user:pass@example.com/path
        """
        let out = TelemetryScrubber.scrub(input)
        for secret in ["alice", "bob@example.com", "carol", "abc.def-123", "sk-live_ABCDEFGHIJKL", "xyz", "hunter2",
                       "eyJhbGciOiJIUzI1NiJ9", "AKIAABCDEFGHIJKLMNOP", "user:pass"] {
            XCTAssertFalse(out.contains(secret), "\(secret) leaked: \(out)")
        }
        XCTAssertTrue(out.contains("open [path] for [email]"), out)
        XCTAssertTrue(out.contains("[url]"), out)
        XCTAssertFalse(out.contains("example.com"))
    }

    func testRedactsEveryURLAndPathIncludingProfileStores() {
        let input = "failed loading https://bank.example/statements?id=7 from ~/Library/WebKit/town.vapor.browser/WebsiteData/Default/5C1B and /var/folders/xy/T/upload.pdf (file:///tmp/a.html)"
        let out = TelemetryScrubber.scrub(input)
        for leak in ["bank.example", "statements", "WebKit", "town.vapor.browser", "5C1B", "upload.pdf", "a.html", "/tmp"] {
            XCTAssertFalse(out.contains(leak), "\(leak) leaked: \(out)")
        }
        XCTAssertEqual(out, "failed loading [url] from [path] and [path] ([url])")
    }

    func testCapsMessagesAtOneKilobyte() {
        let out = TelemetryScrubber.scrub(String(repeating: "é", count: 2_000))
        XCTAssertLessThanOrEqual(out.utf8.count, 1024)
    }

    func testCrashReportHasNoPathsAndAStableFingerprint() throws {
        let crash = CrashReportInput(
            appVersion: "0.7.1", exceptionType: 1, signal: 11,
            objcExceptionFormat: "*** -[NSURL initFileURLWithPath:]: nil string parameter at %@ /Users/alice/secret.txt",
            frames: [.init(module: "/Applications/VaporBrowser.app/Contents/MacOS/vapor-browser", offset: 0x1a2b),
                     .init(module: "/System/Library/Frameworks/AppKit.framework/AppKit", offset: 0x10)]
        )
        let first = CrashReportBuilder.exceptionProperties(crash)
        let second = CrashReportBuilder.exceptionProperties(crash)
        XCTAssertEqual(first["$exception_fingerprint"], second["$exception_fingerprint"])
        let data = try JSONEncoder().encode(JSONValue.object(first))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/Users"))
        XCTAssertFalse(text.contains("/Applications"))
        XCTAssertFalse(text.contains("alice"))
        XCTAssertTrue(text.contains("EXC_BAD_ACCESS"))
        XCTAssertTrue(text.contains("\"vapor-browser\""))
        XCTAssertTrue(text.contains("0x1a2b"))
        XCTAssertEqual(first["handled"], .bool(false))
    }

    func testSaltedHashDependsOnSalt() {
        XCTAssertNotEqual(TelemetryScrubber.saltedHash("v", salt: "a"), TelemetryScrubber.saltedHash("v", salt: "b"))
        XCTAssertEqual(TelemetryScrubber.saltedHash("v", salt: "a").count, 64)
    }
}

final class TelemetryRecorderTests: XCTestCase {
    private var dir: URL!
    private var store: TelemetryConsentStore!
    private var paths: TelemetryPaths!
    private let clock = Box(Date(timeIntervalSince1970: 1_796_000_000))
    private let printed = Box<[String]>([])

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("telemetry-rec-\(UUID().uuidString)")
        store = TelemetryConsentStore(fileURL: dir.appendingPathComponent("config/vapor/telemetry.json"))
        paths = TelemetryPaths(directory: dir.appendingPathComponent("state"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func recorder(_ vars: [String: String] = [:], official: Bool = true,
                          managed: @escaping @Sendable () -> Bool = { false }) -> TelemetryRecorder {
        let clock = self.clock
        let printed = self.printed
        return TelemetryRecorder(
            consentStore: store, paths: paths,
            environment: TelemetryEnvironment(variables: vars, isOfficialBuild: official, isDebugBuild: false, managedDisable: false),
            context: TelemetryContext(appVersion: "0.7.1", build: "15", channel: "stable", osVersion: "27.2", arch: "aarch64", installMethod: .script),
            now: { clock.value },
            managedDisable: managed,
            debugSink: { printed.value.append($0) }
        )
    }

    private func spooledNames(_ recorder: TelemetryRecorder) throws -> [String] {
        try recorder.spooledEvents().map { try JSONDecoder().decode(TelemetryEvent.self, from: $0.data).event }
    }

    func testNonInteractiveFirstRunRecordsNothing() throws {
        let recorder = recorder()
        XCTAssertFalse(recorder.showNoticeIfNeeded(interactive: false) { XCTFail("no notice without a terminal") })
        recorder.record("command_run", TelemetryEvents.commandRun(command: "open", exitCode: 0, seconds: 1).1)
        XCTAssertEqual(try spooledNames(recorder), [])
        XCTAssertNil(store.load()?.noticeShownAt)
    }

    func testAfterTheNoticeEventsSpoolWithFirstRunAndOneDailyActive() throws {
        let recorder = recorder()
        var displayed = false
        XCTAssertTrue(recorder.showNoticeIfNeeded(interactive: true) { displayed = true })
        XCTAssertTrue(displayed)
        XCTAssertFalse(recorder.showNoticeIfNeeded(interactive: true) { XCTFail("shown once") })
        recorder.record("command_run", TelemetryEvents.commandRun(command: "open", exitCode: 0, seconds: 1).1)
        recorder.record("command_run", TelemetryEvents.commandRun(command: "click", exitCode: 0, seconds: 1).1)
        recorder.recordDailyActive()
        XCTAssertEqual(try spooledNames(recorder).sorted(),
                       ["app_daily_active", "command_run", "command_run", "install_first_run"])
        clock.value = clock.value.addingTimeInterval(24 * 60 * 60)
        recorder.recordDailyActive()
        XCTAssertEqual(try spooledNames(recorder).filter { $0 == "app_daily_active" }.count, 2)
        let mode = try FileManager.default.attributesOfItem(atPath: recorder.spooledEvents()[0].url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testDisabledAndOverriddenRunsSpoolNothing() throws {
        _ = try store.loadOrCreate()
        _ = try store.markNoticeShown()
        recorder(["DO_NOT_TRACK": "1"]).record("app_daily_active")
        recorder(official: false).record("app_daily_active")
        _ = try store.disable()
        recorder().record("app_daily_active")
        XCTAssertEqual(try spooledNames(recorder()), [])
    }

    func testDebugPrintsAndSpoolsNothing() throws {
        _ = try store.loadOrCreate()
        _ = try store.markNoticeShown()
        let recorder = recorder(["VAPOR_TELEMETRY_DEBUG": "1"], official: false)
        recorder.record("feature_used", TelemetryEvents.featureUsed(.screenshot).1)
        XCTAssertEqual(try spooledNames(recorder), [])
        XCTAssertTrue(printed.value.contains { $0.contains("\"feature_used\"") })
    }

    func testUpdateAppliedUsesThePendingMethod() throws {
        _ = try store.loadOrCreate()
        _ = try store.markNoticeShown()
        let recorder = recorder()
        recorder.noteRunningVersion("0.7.0", fallbackMethod: .script)
        recorder.notePendingUpdate(method: .sparkle)
        recorder.noteRunningVersion("0.7.1", fallbackMethod: .script)
        let applied = try recorder.spooledEvents().map { try JSONDecoder().decode(TelemetryEvent.self, from: $0.data) }
            .filter { $0.event == "update_applied" }
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(applied.first?.properties["method"], .string("sparkle"))
        XCTAssertEqual(applied.first?.properties["from_version"], .string("0.7.0"))
    }

    // spec[verify telemetry.identity.re-enable-rotates]
    func testResetRetiresTheVersionAndPendingInstaller() throws {
        _ = try store.loadOrCreate()
        try store.markNoticeShown()
        let recorder = recorder()
        recorder.noteRunningVersion("0.7.0", fallbackMethod: .unknown)
        recorder.notePendingUpdate(method: .sparkle)
        try store.reset()
        recorder.noteRunningVersion("0.7.1", fallbackMethod: .unknown)
        XCTAssertTrue(recorder.spooledEvents().isEmpty)
        recorder.noteRunningVersion("0.7.2", fallbackMethod: .unknown)
        let events = try recorder.spooledEvents().map { try JSONDecoder().decode(TelemetryEvent.self, from: $0.data) }
        let applied = try XCTUnwrap(events.first { $0.event == "update_applied" })
        XCTAssertEqual(applied.properties["from_version"], .string("0.7.1"))
        XCTAssertEqual(applied.properties["method"], .string("unknown"))
    }

    // spec[verify telemetry.consent.notice-first]
    func testUnreportedLaunchCannotSupplyAnUpdateBaseline() throws {
        _ = try store.loadOrCreate()
        let recorder = recorder()
        recorder.noteRunningVersion("0.7.0", fallbackMethod: .unknown)
        try store.markNoticeShown()
        recorder.noteRunningVersion("0.7.1", fallbackMethod: .unknown)
        let blocked = self.recorder(["DO_NOT_TRACK": "1"])
        blocked.notePendingUpdate(method: .sparkle)
        blocked.noteRunningVersion("0.7.2", fallbackMethod: .unknown)
        recorder.noteRunningVersion("0.7.3", fallbackMethod: .unknown)
        XCTAssertFalse(try spooledNames(recorder).contains("update_applied"))
    }

    func testOnlyNewerStableReleasesCountAcrossRepeatLaunchesAndRollbacks() throws {
        _ = try store.loadOrCreate()
        try store.markNoticeShown()
        let recorder = recorder()
        for version in ["0.7.9", "0.7.10", "0.7.10", "0.7.8", "0.7.10", "0.8.0-rc.1", "0.7",
                        "0.7.10+build", "0.07.99", "0.0.1.2", "1000000000.0.0", "0..10"] {
            recorder.noteRunningVersion(version, fallbackMethod: .unknown)
        }
        let applied = try recorder.spooledEvents().map { try JSONDecoder().decode(TelemetryEvent.self, from: $0.data) }
            .filter { $0.event == "update_applied" }
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(applied.first?.properties["from_version"], .string("0.7.9"))
        XCTAssertEqual(applied.first?.properties["to_version"], .string("0.7.10"))
    }

    func testFirstEligibleActivityAfterServiceStartupStartsTheComparison() throws {
        let recorder = recorder()
        recorder.noteRunningVersion("0.7.1", fallbackMethod: .unknown)
        XCTAssertTrue(recorder.showNoticeIfNeeded(interactive: true) {})
        recorder.recordDailyActive()
        recorder.notePendingUpdate(method: .sparkle)
        recorder.noteRunningVersion("0.7.2", fallbackMethod: .unknown)
        let events = try recorder.spooledEvents().map { try JSONDecoder().decode(TelemetryEvent.self, from: $0.data) }
        let applied = try XCTUnwrap(events.first { $0.event == "update_applied" })
        XCTAssertEqual(applied.properties["from_version"], .string("0.7.1"))
        XCTAssertEqual(applied.properties["method"], .string("sparkle"))
    }

    func testFlushSendsBatchesAndKeepsEventsWhenSendingFails() async throws {
        _ = try store.loadOrCreate()
        _ = try store.markNoticeShown()
        let recorder = recorder()
        for _ in 0..<3 { recorder.record("feature_used", TelemetryEvents.featureUsed(.snapshot).1) }
        let failing = TelemetryUploader { _ in throw URLError(.notConnectedToInternet) }
        let failed = await failing.flush(recorder)
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(recorder.spooledEvents().count, 5)

        let requests = Box<[URLRequest]>([])
        let working = TelemetryUploader { request in
            requests.value.append(request)
            return (Data(#"{"status":1}"#.utf8), 200)
        }
        let sent = await working.flush(recorder)
        XCTAssertEqual(sent, 5)
        XCTAssertEqual(recorder.spooledEvents().count, 0)
        XCTAssertEqual(requests.value.first?.url, TelemetryUploader.batchURL)
        let body = try XCTUnwrap(requests.value.first?.httpBody)
        let batch = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        XCTAssertEqual((batch?["batch"] as? [Any])?.count, 5)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains(store.load()!.salt), "the salt is never sent")
    }

    // spec[verify telemetry.identity.re-enable-rotates]
    func testHandoffWorkCannotCrossNoticeOrConsentChanges() throws {
        _ = try store.loadOrCreate()
        let recorder = recorder()
        XCTAssertNil(recorder.prepareFeature(.handoffStarted))
        try store.markNoticeShown()
        let queued = try XCTUnwrap(recorder.prepareFeature(.handoffDone))
        try store.disable()
        XCTAssertNil(recorder.prepareFeature(.handoffCancelled))
        try store.enable()
        queued()
        XCTAssertTrue(recorder.spooledEvents().isEmpty)
        let current = try XCTUnwrap(recorder.prepareFeature(.handoffStarted))
        current()
        XCTAssertEqual(try spooledNames(recorder).filter { $0 == "feature_used" }.count, 1)
    }

    func testResetAfterProxyFailureRetiresOldEventsAndPreservesNewOnes() async throws {
        _ = try store.loadOrCreate()
        let old = try store.markNoticeShown()
        let recorder = recorder()
        recorder.record("feature_used", TelemetryEvents.featureUsed(.handoffDone).1)
        let unavailable = TelemetryUploader { _ in (Data(), 503) }
        await unavailable.flush(recorder)
        XCTAssertEqual(recorder.spooledEvents().count, 3)
        let current = try store.reset()
        recorder.record("feature_used", TelemetryEvents.featureUsed(.handoffStarted).1)
        let sent = Box<[URLRequest]>([])
        let uploader = TelemetryUploader { request in
            sent.value.append(request)
            return (Data(), 200)
        }
        let count = await uploader.flush(recorder)
        XCTAssertEqual(count, 3)
        let body = String(decoding: try XCTUnwrap(sent.value.first?.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains(current.installId))
        XCTAssertFalse(body.contains(old.installId))
        XCTAssertFalse(body.contains("handoff_done"))
        XCTAssertTrue(recorder.spooledEvents().isEmpty)
    }

    func testResetBetweenBatchesStopsFurtherSends() async throws {
        _ = try store.loadOrCreate()
        try store.markNoticeShown()
        let recorder = recorder()
        for _ in 0..<TelemetryUploader.maxBatchEvents {
            recorder.record("feature_used", TelemetryEvents.featureUsed(.handoffStarted).1)
        }
        let shared = try XCTUnwrap(store)
        let sent = Box(0)
        let uploader = TelemetryUploader { _ in
            sent.value += 1
            try shared.reset()
            return (Data(), 200)
        }
        let count = await uploader.flush(recorder)
        XCTAssertEqual(count, TelemetryUploader.maxBatchEvents)
        await uploader.flush(recorder)
        XCTAssertEqual(sent.value, 1)
        XCTAssertTrue(recorder.spooledEvents().isEmpty)
    }

    func testConfirmedHandoffDeliveryRetriesTheSameEventsAndExcludesPermanentRejections() async throws {
        _ = try store.loadOrCreate()
        _ = try store.markNoticeShown()
        let recorder = recorder()
        recorder.record("feature_used", TelemetryEvents.featureUsed(.handoffStarted).1)
        let requests = Box<[URLRequest]>([])
        for code in [429, 503, 200] {
            let uploader = TelemetryUploader { request in
                requests.value.append(request)
                return (Data(), code)
            }
            let delivered = await uploader.flush(recorder)
            XCTAssertEqual(delivered, code == 200 ? 3 : 0)
        }
        XCTAssertEqual(requests.value.count, 3)
        let original = try XCTUnwrap(requests.value.first?.httpBody)
        for request in requests.value {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Vapor-Confirm"), "1")
            XCTAssertEqual(request.httpBody, original)
        }
        recorder.record("feature_used", TelemetryEvents.featureUsed(.handoffDone).1)
        let rejecting = TelemetryUploader { _ in (Data(), 400) }
        let delivered = await rejecting.flush(recorder)
        XCTAssertEqual(delivered, 0)
        XCTAssertTrue(recorder.spooledEvents().isEmpty)
    }

    // spec[verify telemetry.consent.notice-first]
    // spec[verify telemetry.consent.overrides+2]
    func testConfigMakesNoRequestWithoutLocalPermission() async throws {
        let requests = Box(0)
        let uploader = TelemetryUploader { _ in
            requests.value += 1
            throw URLError(.timedOut)
        }
        await uploader.refreshRemoteConfig(recorder())
        _ = try store.loadOrCreate()
        await uploader.refreshRemoteConfig(recorder())
        _ = try store.markNoticeShown()
        for blocked in [recorder(["VAPOR_TELEMETRY_DISABLED": "1"]), recorder(["DO_NOT_TRACK": "1"]),
                        recorder(["CI": ""]), recorder(["VAPOR_TELEMETRY_DEBUG": "1"]), recorder(official: false)] {
            await uploader.refreshRemoteConfig(blocked)
        }
        try store.disable()
        await uploader.refreshRemoteConfig(recorder())
        try Data("invalid".utf8).write(to: store.fileURL)
        await uploader.refreshRemoteConfig(recorder())
        XCTAssertEqual(requests.value, 0)
    }

    // spec[verify telemetry.consent.overrides+2]
    func testManagedOptOutTakesEffectInTheRunningService() async throws {
        _ = try store.loadOrCreate()
        try store.markNoticeShown()
        let managed = Box(false)
        let recorder = recorder(managed: { managed.value })
        recorder.recordDailyActive()
        XCTAssertFalse(recorder.spooledEvents().isEmpty)
        managed.value = true
        XCTAssertEqual(recorder.currentState(), .off([.managedPreference]))
        let uploader = TelemetryUploader { _ in
            XCTFail("No request is allowed after a managed opt-out")
            throw URLError(.cancelled)
        }
        await uploader.refreshRemoteConfig(recorder)
        await uploader.flush(recorder)
        XCTAssertTrue(recorder.spooledEvents().isEmpty)
    }

    // spec[verify telemetry.identity.re-enable-rotates]
    func testOldConfigResponseCannotEraseEventsAfterReset() async throws {
        _ = try store.loadOrCreate()
        try store.markNoticeShown()
        let recorder = recorder()
        let uploader = TelemetryUploader { _ in
            try recorder.consentStore.reset()
            recorder.recordDailyActive()
            return (Data(#"{"enabled":false}"#.utf8), 200)
        }
        await uploader.refreshRemoteConfig(recorder)
        XCTAssertEqual(recorder.currentState(), .on)
        XCTAssertTrue(recorder.remoteConfigIsStale)
        XCTAssertEqual(try spooledNames(recorder).sorted(), ["app_daily_active", "install_first_run"])
    }

    // spec[verify telemetry.proxy.only-destination]
    func testNeverResendTelemetryToARedirectTarget() throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: TelemetryUploader.batchURL)
        let target = try XCTUnwrap(URL(string: "https://example.invalid/"))
        let response = try XCTUnwrap(HTTPURLResponse(url: TelemetryUploader.batchURL, statusCode: 307,
                                                     httpVersion: nil, headerFields: ["Location": target.absoluteString]))
        let called = Box(false)
        TelemetryUploader.RejectRedirects().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                                     newRequest: URLRequest(url: target)) { redirected in
            called.value = true
            XCTAssertNil(redirected)
        }
        XCTAssertTrue(called.value)
    }

    // spec[verify telemetry.consent.remote-off]
    func testCachedRemoteOffCanRecoverOnlyAfterLocalNotice() async throws {
        let recorder = recorder()
        recorder.storeRemoteConfig(enabled: false)
        clock.value = clock.value.addingTimeInterval(2 * 24 * 60 * 60)
        let requests = Box(0)
        let uploader = TelemetryUploader { request in
            XCTAssertEqual(request.url, TelemetryUploader.configURL)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            requests.value += 1
            return (Data(#"{"enabled":true}"#.utf8), 200)
        }
        await uploader.refreshRemoteConfig(recorder)
        XCTAssertEqual(requests.value, 0)
        XCTAssertTrue(recorder.showNoticeIfNeeded(interactive: true) {})
        XCTAssertFalse(recorder.currentState().sends)
        await uploader.refreshRemoteConfig(recorder)
        XCTAssertEqual(requests.value, 1)
        XCTAssertEqual(recorder.currentState(), .on)
        await uploader.refreshRemoteConfig(recorder)
        XCTAssertEqual(requests.value, 1)
    }

    func testRemoteKillSwitchStopsRecordingAndPurgesTheSpool() async throws {
        _ = try store.loadOrCreate()
        _ = try store.markNoticeShown()
        let recorder = recorder()
        recorder.record("app_daily_active")
        XCTAssertFalse(recorder.spooledEvents().isEmpty)
        let config = TelemetryUploader { _ in (Data(#"{"enabled":false,"sampleRate":1.0,"minVersion":{}}"#.utf8), 200) }
        await config.refreshRemoteConfig(recorder)
        XCTAssertEqual(recorder.currentState(), .off([.remoteSwitch]))
        XCTAssertTrue(recorder.spooledEvents().isEmpty)
        let failing = TelemetryUploader { _ in throw URLError(.timedOut) }
        clock.value = clock.value.addingTimeInterval(2 * 24 * 60 * 60)
        await failing.refreshRemoteConfig(recorder)
        XCTAssertEqual(recorder.currentState(), .off([.remoteSwitch]), "a failed fetch changes nothing")
        let invalid = TelemetryUploader { _ in (Data(#"{"enabled":1}"#.utf8), 200) }
        await invalid.refreshRemoteConfig(recorder)
        XCTAssertEqual(recorder.currentState(), .off([.remoteSwitch]), "an integer cannot enable uploads")
    }

    func testACrashIsRecordedOnceAcrossProcesses() throws {
        _ = try store.loadOrCreate()
        _ = try store.markNoticeShown()
        let crash = CrashReportInput(appVersion: "0.7.1", signal: 11, occurredAt: Date(timeIntervalSince1970: 1_000),
                                     frames: [.init(module: "vapor-browser", offset: 1)])
        recorder().recordCrash(crash)
        recorder().recordCrash(crash)
        var later = crash
        later.occurredAt = Date(timeIntervalSince1970: 2_000)
        recorder().recordCrash(later)
        XCTAssertEqual(try spooledNames(recorder()).filter { $0 == "$exception" }.count, 2)
    }

    func testBatchesRespectCountLimit() {
        let events = (0..<250).map { (url: URL(fileURLWithPath: "/tmp/\($0)"), data: Data("{}".utf8)) }
        XCTAssertEqual(TelemetryUploader.batches(events).map(\.count), [100, 100, 50])
    }
}

final class UpdatePolicyTests: XCTestCase {
    func testUpdateModePrecedence() {
        XCTAssertEqual(UpdateSettings.mode(env: [:], configTOML: nil, embeddedInAnotherApp: false).0, .auto)
        XCTAssertEqual(UpdateSettings.mode(env: [:], configTOML: nil, embeddedInAnotherApp: true).0, .off)
        XCTAssertEqual(UpdateSettings.mode(env: ["VAPOR_DISABLE_UPDATES": "1"], configTOML: nil, embeddedInAnotherApp: false).0, .off)
        XCTAssertEqual(UpdateSettings.mode(env: ["VAPOR_DISABLE_AUTOUPDATE": "1"], configTOML: nil, embeddedInAnotherApp: false).0, .off)
        XCTAssertEqual(UpdateSettings.mode(env: ["CI": "true"], configTOML: nil, embeddedInAnotherApp: false).0, .off)
        XCTAssertEqual(UpdateSettings.mode(env: [:], configTOML: "[update]\nmode = \"off\"\n", embeddedInAnotherApp: false).0, .off)
        XCTAssertEqual(UpdateSettings.mode(env: [:], configTOML: "[update]\nmode = 'notify' # comment\n", embeddedInAnotherApp: false).0, .notify)
    }

    func testTomlReaderOnlyReadsUpdateMode() {
        XCTAssertNil(UpdateSettings.configuredMode(toml: "[other]\nmode = \"off\"\n"))
        XCTAssertNil(UpdateSettings.configuredMode(toml: "[update]\nmode = \"sometimes\"\n"))
        XCTAssertEqual(UpdateSettings.configuredMode(toml: "x = 1\n[update]\nchannel = \"beta\"\nmode=\"auto\"\n[later]\n"), .auto)
    }

    private func decide(installed: String? = "0.8.0", atStart: String? = "0.7.1", launchd: Bool = true,
                        idleForMs: UInt64 = ServiceRestartPolicy.minimumIdleMs) -> ServiceRestartPolicy.Decision {
        ServiceRestartPolicy.decide(runningVersion: "0.7.1", installedVersion: installed, installedVersionAtStart: atStart,
                                    managedByLaunchd: launchd, idleForMs: idleForMs)
    }

    func testRestartsOnlyAfterAMinuteWithNoTabOrRequest() {
        XCTAssertEqual(decide(), .restart(installedVersion: "0.8.0"))
        XCTAssertEqual(decide(idleForMs: ServiceRestartPolicy.minimumIdleMs - 1), .waitForIdle(installedVersion: "0.8.0"))
        XCTAssertEqual(decide(idleForMs: 0), .waitForIdle(installedVersion: "0.8.0"))
    }

    func testServiceVersionChangeWaitsForAnIdleMinuteOfSamples() {
        func sample(_ activity: Range<UInt64>) -> ServiceRestartPolicy.Decision {
            var tracker = ServiceIdleTracker()
            let interval = UInt64(ServiceRestartPolicy.checkInterval * 1_000)
            for now in stride(from: UInt64(0), through: 60_000, by: Int(interval)) {
                tracker.observe(idle: !activity.contains(now), nowMs: now)
            }
            return decide(idleForMs: tracker.idleForMs(nowMs: 60_000))
        }
        XCTAssertEqual(sample(14_000..<16_000), .waitForIdle(installedVersion: "0.8.0"))
        XCTAssertEqual(sample(16_000..<20_000), .restart(installedVersion: "0.8.0"))
    }

    func testIdleMeansNoTabNoRequestNoWindowContinuously() {
        XCTAssertTrue(ServiceIdleTracker.isIdle(openTabs: 0, inFlightRequests: 0, hasVisibleDesktopWindow: false))
        XCTAssertFalse(ServiceIdleTracker.isIdle(openTabs: 1, inFlightRequests: 0, hasVisibleDesktopWindow: false),
                       "an open tab, even a quiet one, is a live session")
        XCTAssertFalse(ServiceIdleTracker.isIdle(openTabs: 0, inFlightRequests: 1, hasVisibleDesktopWindow: false))
        XCTAssertFalse(ServiceIdleTracker.isIdle(openTabs: 0, inFlightRequests: 0, hasVisibleDesktopWindow: true))
        XCTAssertFalse(ServiceIdleTracker.isIdle(openTabs: 0, inFlightRequests: 0, hasVisibleDesktopWindow: false,
                                                 hasTemporaryAgentConnection: true))
        var tracker = ServiceIdleTracker()
        tracker.observe(idle: true, nowMs: 1_000)
        tracker.observe(idle: true, nowMs: 31_000)
        XCTAssertEqual(tracker.idleForMs(nowMs: 61_000), 60_000)
        tracker.observe(idle: false, nowMs: 62_000)
        XCTAssertEqual(tracker.idleForMs(nowMs: 62_000), 0)
        tracker.observe(idle: true, nowMs: 70_000)
        XCTAssertEqual(tracker.idleForMs(nowMs: 100_000), 30_000, "a busy moment restarts the minute")
    }

    func testNoRestartWithoutLaunchdOrAChangeSinceStart() {
        XCTAssertEqual(decide(launchd: false), .none, "launchd would not start a CLI-started daemon again")
        XCTAssertEqual(decide(installed: "0.7.1"), .none)
        XCTAssertEqual(decide(installed: nil), .none)
        XCTAssertEqual(decide(installed: "0.8.0", atStart: "0.8.0"), .none, "a mismatched development bundle must not loop")
    }

    func testSparkleRelaunchPreservesTheTypeOfProcess() {
        XCTAssertTrue(ServiceRestartPolicy.canRelaunch(desktop: true, managedByLaunchd: false))
        XCTAssertTrue(ServiceRestartPolicy.canRelaunch(desktop: false, managedByLaunchd: true))
        XCTAssertFalse(ServiceRestartPolicy.canRelaunch(desktop: false, managedByLaunchd: false),
                       "A service started at a terminal would lose its listener and options.")
    }

    func testLaunchdJobDetection() {
        XCTAssertTrue(ServiceRestartPolicy.isLaunchdJob(env: ["XPC_SERVICE_NAME": "town.vapor.browser"]))
        XCTAssertFalse(ServiceRestartPolicy.isLaunchdJob(env: ["XPC_SERVICE_NAME": "0"]))
        XCTAssertFalse(ServiceRestartPolicy.isLaunchdJob(env: [:]))
    }

    func testFeaturesShapeMatchesTheDaemonHandshake() throws {
        let idle = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DaemonFeatures(version: "0.7.1", updatePending: nil, liveSessions: 2))) as? [String: Any]
        XCTAssertEqual(idle?["version"] as? String, "0.7.1")
        XCTAssertTrue(idle?["updatePending"] is NSNull)
        XCTAssertEqual(idle?["liveSessions"] as? Int, 2)
        XCTAssertEqual((idle?["daemonProtocol"] as? [String: Int])?["min"], 1)
        let pending = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DaemonFeatures(version: "0.7.1", updatePending: "0.8.0", liveSessions: 0))) as? [String: Any]
        XCTAssertEqual((pending?["updatePending"] as? [String: String])?["version"], "0.8.0")
        let off = DaemonFeatures(version: "0.7.1", updatePending: nil, liveSessions: 0, updateMode: .off, updateModeReason: "CI is set")
        XCTAssertEqual(try JSONDecoder().decode(DaemonFeatures.self, from: JSONEncoder().encode(off)).updates.mode, "off")
    }
}
