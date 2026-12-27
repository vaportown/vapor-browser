// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import XCTest

final class HandoffPresentationTests: XCTestCase {
    // MARK: Presence

    func testClassifierOrdersAwayCallVideoTypingAndIdle() {
        func state(_ facts: PresenceFacts) -> PresenceState? { PresenceClassifier.classify(facts).state }
        XCTAssertEqual(state(PresenceFacts(locked: true, camera: true)), .away)
        XCTAssertEqual(state(PresenceFacts(displaysOnline: 0)), .away)
        XCTAssertEqual(state(PresenceFacts(displaysAwake: 0)), .away)
        XCTAssertEqual(state(PresenceFacts(camera: true)), .call)
        XCTAssertEqual(state(PresenceFacts(microphone: nil)), .call, "An unknown device reading errs toward busy")
        XCTAssertEqual(state(PresenceFacts(screenSharing: true)), .call)
        XCTAssertEqual(state(PresenceFacts(microphone: true)), .call)
        XCTAssertEqual(state(PresenceFacts(video: ["IINA"])), .video)
        XCTAssertEqual(state(PresenceFacts(video: nil)), .video)
        XCTAssertEqual(state(PresenceFacts(keyIdleSeconds: 4)), .typing)
        XCTAssertEqual(state(PresenceFacts(keyIdleSeconds: 301)), .idle)
        let unavailable = PresenceClassifier.classify(PresenceFacts(available: false, unavailableReason: "no GUI session"))
        XCTAssertNil(unavailable.state)
        XCTAssertNil(unavailable.busy)
        XCTAssertEqual(unavailable.reason, "no GUI session")
        XCTAssertEqual(PresenceClassifier.classify(PresenceFacts(keyIdleSeconds: 4)).reason, "typed 4s ago")
        XCTAssertEqual(PresenceClassifier.durationText(7_500), "2h05m")
    }

    func testReportWritesUnknownReadingsAsNull() throws {
        let report = PresenceClassifier.classify(PresenceFacts(keyIdleSeconds: 2.345, microphone: nil))
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any]
        let facts = object?["facts"] as? [String: Any]
        XCTAssertEqual(object?["state"] as? String, "call")
        XCTAssertTrue(facts?["microphone"] is NSNull)
        XCTAssertEqual(facts?["keyIdleSeconds"] as? Double, 2.3)
    }

    func testVideoFilterSkipsKeepAwakeAgentsAndThisProcess() {
        let processes: [Int32: PresenceProcess] = [
            10: PresenceProcess(name: "IINA", ppid: 1),
            20: PresenceProcess(name: "caffeinate", ppid: 1),
            30: PresenceProcess(name: "node", ppid: 31),
            31: PresenceProcess(name: "claude", ppid: 1),
            40: PresenceProcess(name: "vapor-browser", ppid: 1),
        ]
        let assertions = [
            PresencePowerAssertion(pid: 10, process: "IINA", type: "PreventUserIdleDisplaySleep"),
            PresencePowerAssertion(pid: 10, process: "IINA", type: "PreventUserIdleSystemSleep"),
            PresencePowerAssertion(pid: 20, process: "caffeinate", type: "PreventUserIdleDisplaySleep"),
            PresencePowerAssertion(pid: 30, process: "node", type: "NoDisplaySleepAssertion"),
            PresencePowerAssertion(pid: 40, process: "vapor-browser", type: "PreventUserIdleDisplaySleep"),
            PresencePowerAssertion(pid: 50, process: "Music", type: "Other", trueType: "PreventUserIdleDisplaySleep"),
        ]
        XCTAssertEqual(PresenceVideoFilter.video(assertions, ignoring: [40]) { processes[$0] }, ["IINA", "Music"])
    }

    func testVideoFilterSkipsVaporKeepAwakeAssertionsByName() {
        // The display assertions `pmset -g assertions` listed on a Mac running the Vapor app with no
        // video playing, as replayed in vapord's test, plus a browser playing video at the end.
        let idleMac = [
            PresencePowerAssertion(pid: 83101, process: "Vapor", type: "PreventUserIdleDisplaySleep", name: "Vapor Keep unlocked"),
            PresencePowerAssertion(pid: 73117, process: "caffeinate", type: "PreventUserIdleDisplaySleep",
                                   name: "caffeinate command-line tool"),
            // The same label under another process name, such as a renamed build.
            PresencePowerAssertion(pid: 83102, process: "Vapor Preview", type: "PreventUserIdleDisplaySleep",
                                   name: "Vapor Keep unlocked"),
            PresencePowerAssertion(pid: 83103, process: "vapor-helper", type: "PreventUserIdleDisplaySleep",
                                   name: "Keep awake while Vapor is open"),
        ]
        let unknown: (Int32) -> PresenceProcess? = { _ in nil }
        XCTAssertEqual(PresenceVideoFilter.video(idleMac, processInfo: unknown), [])
        XCTAssertNotEqual(PresenceClassifier.classify(PresenceFacts(video: PresenceVideoFilter.video(idleMac, processInfo: unknown))).state,
                          .video)
        let playing = idleMac + [
            PresencePowerAssertion(pid: 82105, process: "Google Chrome", type: "PreventUserIdleDisplaySleep", name: "Video Wake Lock"),
        ]
        XCTAssertEqual(PresenceVideoFilter.video(playing, processInfo: unknown), ["Google Chrome"])
        // vapord and the vapor CLI, and anything they start, are agents.
        let tree: [Int32: PresenceProcess] = [
            5: PresenceProcess(name: "vapord", ppid: 1),
            6: PresenceProcess(name: "node", ppid: 5),
        ]
        let child = [PresencePowerAssertion(pid: 6, process: "node", type: "PreventUserIdleDisplaySleep", name: "build")]
        XCTAssertEqual(PresenceVideoFilter.video(child) { tree[$0] }, [])
    }

    func testVideoFilterSkipsWebKitHelpersOfThisProcess() {
        // WebKit's media process is a launchd child; macOS holds the app that owns the web view responsible for it.
        let processes: [Int32: PresenceProcess] = [
            60: PresenceProcess(name: "com.apple.WebKit.GPU", ppid: 1, responsible: 40),
            70: PresenceProcess(name: "com.apple.WebKit.GPU", ppid: 1, responsible: 80),
            80: PresenceProcess(name: "Safari", ppid: 1, responsible: 80),
        ]
        let assertions = [
            PresencePowerAssertion(pid: 60, process: "com.apple.WebKit.GPU", type: "PreventUserIdleDisplaySleep"),
            PresencePowerAssertion(pid: 70, process: "com.apple.WebKit.GPU", type: "PreventUserIdleDisplaySleep"),
            PresencePowerAssertion(pid: 90, process: "coreaudiod", type: "PreventUserIdleDisplaySleep", onBehalfOf: 40),
        ]
        XCTAssertEqual(PresenceVideoFilter.video(assertions, ignoring: [40]) { processes[$0] }, ["com.apple.WebKit.GPU"],
                       "Safari's video counts; this process's own helpers do not")
    }

    func testAnotherAccountAtTheConsoleCountsAsAway() {
        let report = PresenceClassifier.classify(PresenceFacts(onConsole: false))
        XCTAssertEqual(report.state, .away)
        XCTAssertEqual(PresentationPolicy().decide(report, now: false, browserIsActive: false, typingWaited: 0),
                       .waitForReturn("another login is using this Mac"))
        XCTAssertEqual(PresenceClassifier.classify(PresenceFacts(onConsole: nil)).state, .idle)
    }

    // MARK: Policy

    private func report(_ facts: PresenceFacts) -> PresenceReport { PresenceClassifier.classify(facts) }

    func testPolicyWaitsWhileAwayAndNowOverridesEverything() {
        let policy = PresentationPolicy()
        let locked = report(PresenceFacts(locked: true))
        XCTAssertEqual(policy.decide(locked, now: false, browserIsActive: true, typingWaited: 0), .waitForReturn("screen locked"))
        XCTAssertEqual(policy.decide(locked, now: true, browserIsActive: false, typingWaited: 0), .activate)
        let unavailable = report(PresenceFacts(available: false))
        XCTAssertEqual(policy.decide(unavailable, now: false, browserIsActive: false, typingWaited: 0), .activate)
    }

    func testPolicyOpensBehindDuringCallsAndKeepsFocusDuringVideo() {
        let policy = PresentationPolicy()
        // A meeting app may be sharing the screen, and Browser cannot see that share: open behind.
        for facts in [PresenceFacts(camera: true), PresenceFacts(microphone: true), PresenceFacts(screenSharing: true),
                      PresenceFacts(screenSharing: nil), PresenceFacts(microphone: nil)] {
            for active in [false, true] {
                XCTAssertEqual(policy.decide(report(facts), now: false, browserIsActive: active, typingWaited: 0),
                               .showBehind(report(facts).reason), "\(facts) active: \(active)")
            }
        }
        XCTAssertEqual(policy.decide(report(PresenceFacts(video: ["IINA"])), now: false, browserIsActive: false, typingWaited: 0),
                       .showWithoutFocus("video playing in IINA"))
        XCTAssertEqual(policy.decide(report(PresenceFacts(video: ["IINA"])), now: false, browserIsActive: true, typingWaited: 0), .activate)
        XCTAssertEqual(policy.decide(report(PresenceFacts(camera: true)), now: true, browserIsActive: false, typingWaited: 0), .activate)
    }

    func testPolicyWaitsForATypingPauseWithinItsLimit() {
        let policy = PresentationPolicy(typingPauseSeconds: 1.5, typingWaitLimitSeconds: 8)
        let typing = report(PresenceFacts(keyIdleSeconds: 0.4))
        XCTAssertEqual(policy.decide(typing, now: false, browserIsActive: false, typingWaited: 3), .waitForTypingPause("typing in another app"))
        XCTAssertEqual(policy.decide(typing, now: false, browserIsActive: false, typingWaited: 8), .showWithoutFocus("typing in another app"))
        // Typing in another Vapor Browser window waits too, so keys never land in the handoff page.
        XCTAssertEqual(policy.decide(typing, now: false, browserIsActive: true, typingWaited: 3), .waitForTypingPause("typing in another window"))
        XCTAssertEqual(policy.decide(typing, now: false, browserIsActive: true, typingWaited: 8), .showWithoutFocus("typing in another window"))
        XCTAssertEqual(policy.decide(report(PresenceFacts(keyIdleSeconds: 2)), now: false, browserIsActive: false, typingWaited: 0), .activate)
        XCTAssertEqual(policy.decide(report(PresenceFacts(keyIdleSeconds: 900)), now: false, browserIsActive: false, typingWaited: 0), .activate)
        XCTAssertEqual(policy.decide(report(PresenceFacts(keyIdleSeconds: nil)), now: false, browserIsActive: false, typingWaited: 0),
                       .showWithoutFocus("key idle time unknown"))
    }

    func testOutcomesNameTheirModeAndOverride() {
        let away = PresentationOutcome(.waitForReturn("screen locked"), presence: .away)
        XCTAssertEqual(away.mode, .waitingForReturn)
        XCTAssertTrue(away.isPending)
        XCTAssertTrue(away.summary.contains("when they return"))
        let behind = PresentationOutcome(.showBehind("screen sharing"), presence: .call)
        XCTAssertFalse(behind.isPending)
        XCTAssertTrue(behind.summary.contains("--now"))
        XCTAssertEqual(PresentationOutcome(.activate, presence: .idle).mode, .shown)
    }

    // MARK: Placement

    func testPlacementUsesThePointerScreenAndFitsTheWindow() {
        let left = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let right = CGRect(x: 1440, y: 0, width: 2560, height: 1415)
        let minimum = CGSize(width: 560, height: 388)
        let preferred = CGSize(width: 1280, height: 900)
        let window = CGRect(x: 100, y: 100, width: 1280, height: 860)

        // Pointer on the right screen: the window moves there, centered, at its own size.
        let moved = WindowPlacement.frame(current: window, screens: [left, right], pointer: CGPoint(x: 2000, y: 500),
                                          minimumSize: minimum, preferredSize: preferred)
        XCTAssertEqual(moved, CGRect(x: 2080, y: 278, width: 1280, height: 860))

        // Already on the pointer screen: it keeps its place.
        let kept = WindowPlacement.frame(current: window, screens: [left, right], pointer: CGPoint(x: 10, y: 10),
                                         minimumSize: minimum, preferredSize: preferred)
        XCTAssertEqual(kept, CGRect(x: 100, y: 15, width: 1280, height: 860))

        // Too tall for a small screen: shrunk to fit inside the visible area.
        let tall = WindowPlacement.frame(current: CGRect(x: 0, y: 0, width: 1280, height: 1300), screens: [left],
                                         pointer: CGPoint(x: 5, y: 5), minimumSize: minimum, preferredSize: preferred)
        XCTAssertTrue(left.contains(tall))

        // A collapsed window gets the preferred size.
        let tiny = WindowPlacement.frame(current: CGRect(x: 4000, y: 4000, width: 10, height: 10), screens: [right],
                                         pointer: CGPoint(x: 0, y: 0), minimumSize: minimum, preferredSize: preferred)
        XCTAssertEqual(tiny.size, preferred)
        XCTAssertTrue(right.contains(tiny))
        XCTAssertEqual(WindowPlacement.frame(current: window, screens: [], pointer: .zero, minimumSize: minimum, preferredSize: preferred), window)
    }

    // MARK: Waiting

    private func poll(_ status: String, tab: String = "tab_3", presentation: PresentationOutcome? = nil) -> Result<DaemonResult, Error> {
        let value = try! JSONValue.fromEncodable(HandoffPoll(status: status, tabId: tab, url: "https://example.invalid/done",
                                                             title: "Done", presentation: presentation))
        return .success(.success(value))
    }

    private struct Dropped: Error {}

    func testWaitSurvivesDroppedConnectionsAndLongWaits() throws {
        var replies: [Result<DaemonResult, Error>] = [
            poll("needsYou", presentation: PresentationOutcome(.waitForReturn("screen locked"), presence: .away)),
            .failure(Dropped()),
            .failure(Dropped()),
            poll("needsYou", presentation: PresentationOutcome(.waitForReturn("screen locked"), presence: .away)),
            poll("needsYou", presentation: PresentationOutcome(.activate, presence: .idle)),
            poll("done"),
        ]
        var commands: [DaemonCommand] = []
        var timeouts: [TimeInterval] = []
        var slept: [TimeInterval] = []
        var reported: [PresentationOutcome.Mode] = []
        let result = HandoffWait(pollSeconds: 25).run(tabId: "tab_3", token: "T", request: { command, timeout in
            commands.append(command)
            timeouts.append(timeout)
            return replies.removeFirst()
        }, sleep: { slept.append($0) }, report: { reported.append($0.mode) })
        XCTAssertEqual(try result.get(), HandoffResult(status: "done", tabId: "tab_3", url: "https://example.invalid/done", title: "Done"))
        XCTAssertEqual(commands.count, 6)
        XCTAssertTrue(commands.allSatisfy { $0 == .awaitHandoff(tabId: "tab_3", token: "T", timeoutSecs: 25) })
        XCTAssertEqual(Set(timeouts), [40], "Each poll stays well inside any idle timeout")
        XCTAssertEqual(slept.filter { $0 != 0.25 }, [0.5, 1], "Back off while the daemon is unreachable")
        XCTAssertEqual(slept.filter { $0 == 0.25 }.count, 3, "Pace replies that came back without holding the request")
        XCTAssertEqual(reported, [.waitingForReturn, .shown], "Report each change once")
    }

    func testImplicitWaitKeepsFirstTokenAcrossPollsAndDrops() throws {
        let first = UUID().uuidString
        let second = UUID().uuidString
        func reply(_ status: String, token: String) -> Result<DaemonResult, Error> {
            .success(.success(.object(["status": .string(status), "waitToken": .string(token),
                                       "tabId": .string("tab_3"), "url": .string(""), "title": .string("Review")])))
        }
        var commands: [DaemonCommand] = []
        let result = HandoffWait().run(tabId: "tab_3", token: nil, request: { command, _ in
            commands.append(command)
            switch commands.count {
            case 1: return reply("needsYou", token: first)
            case 2: return .failure(Dropped())
            default: return reply("done", token: second)
            }
        }, sleep: { _ in })
        XCTAssertEqual(commands, [
            .awaitHandoff(tabId: "tab_3", token: nil, timeoutSecs: 25),
            .awaitHandoff(tabId: "tab_3", token: first, timeoutSecs: 25),
            .awaitHandoff(tabId: "tab_3", token: first, timeoutSecs: 25),
        ])
        XCTAssertEqual(result, .failure(.invalidResponse))
    }

    func testWaitStopsAfterTheDaemonIsUnreachableForTheLimit() {
        var clock = Date(timeIntervalSince1970: 0)
        var calls = 0
        let result = HandoffWait(pollSeconds: 25, unreachableLimit: 120).run(tabId: "tab_3", token: nil, request: { _, _ in
            calls += 1
            return .failure(Dropped())
        }, sleep: { clock += $0 }, now: { clock })
        XCTAssertEqual(result, .failure(.daemonUnavailable))
        XCTAssertGreaterThan(calls, 20)
        XCTAssertTrue(HandoffWaitError.daemonUnavailable.localizedDescription.contains("Vapor Browser quit"))
    }

    func testWaitEndsOnADaemonErrorOrAForeignTab() {
        let ended = HandoffWait().run(tabId: "tab_3", token: "T", request: { _, _ in
            .success(.failure("This handoff ended: Vapor Browser restarted or another request replaced it."))
        }, sleep: { _ in })
        XCTAssertEqual(ended, .failure(.ended("This handoff ended: Vapor Browser restarted or another request replaced it.")))
        let foreign = HandoffWait().run(tabId: "tab_3", token: nil, request: { _, _ in self.poll("done", tab: "tab_9") }, sleep: { _ in })
        XCTAssertEqual(foreign, .failure(.invalidResponse))
        let older = HandoffWait().run(tabId: "tab_3", token: nil, request: { _, _ in
            .success(.failure("Invalid DaemonCommand JSON: unknown case"))
        }, sleep: { _ in })
        XCTAssertEqual(older, .failure(.outdatedDaemon))
        XCTAssertTrue(HandoffWaitError.outdatedDaemon.localizedDescription.contains("Update Vapor Browser"))
    }

    func testWaitReturnsNeedsYouAtItsDeadline() throws {
        var clock = Date(timeIntervalSince1970: 0)
        var holds: [Double] = []
        let result = HandoffWait(pollSeconds: 25).run(tabId: "tab_3", token: nil, deadline: clock.addingTimeInterval(30), request: { command, _ in
            if case let .awaitHandoff(_, _, hold) = command { holds.append(hold); clock += hold }
            return self.poll("needsYou")
        }, sleep: { _ in }, now: { clock })
        XCTAssertEqual(try result.get().status, "needsYou")
        XCTAssertEqual(holds, [25, 5])
    }

    func testPresentAndWaitClaimsThenPollsWithTheToken() throws {
        var commands: [DaemonCommand] = []
        var reported: [PresentationOutcome.Mode] = []
        let waiting = PresentationOutcome(.waitForReturn("screen locked"), presence: .away)
        let reply = PresentReply(message: "Waiting to show window for tab_3 (profile: work)", tabId: "tab_3", profile: "work",
                                 presentation: waiting, waitToken: "TOKEN")
        let result = HandoffWait().presentAndWait(tabId: "tab_3", message: "Sign in", now: false, request: { command, _ in
            commands.append(command)
            if case .presentWindow = command { return .success(.success(try! JSONValue.fromEncodable(reply))) }
            return commands.count == 2 ? self.poll("needsYou", presentation: waiting) : self.poll("cancelled")
        }, sleep: { _ in }, report: { reported.append($0.mode) })
        XCTAssertEqual(try result.get().status, "cancelled")
        XCTAssertEqual(commands, [
            .presentWindow(tabId: "tab_3", message: "Sign in", claim: true, now: false),
            .awaitHandoff(tabId: "tab_3", token: "TOKEN", timeoutSecs: 25),
            .awaitHandoff(tabId: "tab_3", token: "TOKEN", timeoutSecs: 25),
        ])
        XCTAssertEqual(reported, [.waitingForReturn], "The same pending state is reported once")
    }

    func testPresentAndWaitFallsBackForAnOlderDaemon() throws {
        var commands: [DaemonCommand] = []
        var timeouts: [TimeInterval] = []
        let result = HandoffWait().presentAndWait(tabId: "tab_3", message: nil, now: false, request: { command, timeout in
            commands.append(command)
            timeouts.append(timeout)
            if case .presentWindow = command { return .success(.failure("Invalid DaemonCommand JSON: unknown case")) }
            return .success(.success(try! JSONValue.fromEncodable(HandoffResult(status: "done", tabId: "tab_3", url: "u", title: "t"))))
        }, sleep: { _ in })
        XCTAssertEqual(try result.get().status, "done")
        XCTAssertEqual(commands.last, .showWindow(tabId: "tab_3", visible: true, message: nil, wait: true))
        XCTAssertEqual(timeouts, [30, 3600])
    }

    func testOlderDaemonFallbackHonoursTheTimeout() throws {
        var clock = Date(timeIntervalSince1970: 0)
        var timeouts: [TimeInterval] = []
        let result = HandoffWait().presentAndWait(tabId: "tab_3", message: nil, now: false, deadline: clock.addingTimeInterval(90), request: { command, timeout in
            timeouts.append(timeout)
            if case .presentWindow = command { return .success(.failure("Invalid DaemonCommand JSON: unknown case")) }
            clock += timeout
            return .failure(Dropped())
        }, sleep: { _ in }, clock: { clock })
        XCTAssertEqual(try result.get().status, "needsYou")
        XCTAssertEqual(timeouts, [30, 90])
    }

    // MARK: Arguments and help

    func testShowArgumentsRequireATabAndRejectUnknownOptions() throws {
        XCTAssertEqual(try ShowArguments.parse(["tab_1", "--message", "Sign in", "--wait", "--now"]),
                       ShowArguments(tabId: "tab_1", message: "Sign in", wait: true, now: true))
        XCTAssertEqual(try ShowArguments.parse(["--message=Hi", "tab_1", "--url", "http://127.0.0.1:1"]),
                       ShowArguments(tabId: "tab_1", message: "Hi"))
        XCTAssertEqual(try ShowArguments.parse(["tab_1", "--wait", "--timeout", "540"]).timeout, 540)
        XCTAssertEqual(try ShowArguments.parse(["--hide"]), ShowArguments(hide: true))
        XCTAssertEqual(try ShowArguments.parse(["tab_2", "--hide"]), ShowArguments(tabId: "tab_2", hide: true))
        for bad in [[], ["--wait"], ["tab_1", "--bogus"], ["tab_1", "tab_2"], ["tab_1", "--hide", "--wait"],
                    ["tab_1", "--timeout", "5"], ["tab_1", "--wait", "--timeout", "-1"], ["tab_1", "--message"],
                    ["tab_1", "--wait", "--wait"], ["tab_1", "--now=yes"]] {
            XCTAssertThrowsError(try ShowArguments.parse(bad), "\(bad)")
        }
        XCTAssertTrue((try? ShowArguments.parse([])) == nil)
        do { _ = try ShowArguments.parse([]) } catch { XCTAssertTrue(error.localizedDescription.contains("vapor-browser windows")) }
    }

    func testHandoffWaitArguments() throws {
        let token = "0F6E2B1C-7C1D-4D0A-9A55-2E6B1D0C9F11"
        XCTAssertEqual(try HandoffWaitArguments.parse(["tab_1"]), HandoffWaitArguments(tabId: "tab_1", timeout: nil))
        XCTAssertEqual(try HandoffWaitArguments.parse(["tab_1", "--timeout=30", "--url", "http://x"]).timeout, 30)
        XCTAssertEqual(try HandoffWaitArguments.parse(["--token", token, "tab_1"]), HandoffWaitArguments(tabId: "tab_1", token: token))
        for bad in [[], ["tab_1", "tab_2"], ["tab_1", "--timeout"], ["tab_1", "--now"], ["tab_1", "--timeout", "0"],
                    ["tab_1", "--token", "not-a-token"], ["tab_1", "--token=\(token)", "--token", token]] {
            XCTAssertThrowsError(try HandoffWaitArguments.parse(bad), "\(bad)")
        }
    }

    func testHelpFlagStopsAtTheSeparatorAndPicksTheCommandEntries() {
        XCTAssertTrue(CommandHelp.wantsHelp(["tab_1", "--help"]))
        XCTAssertTrue(CommandHelp.wantsHelp(["-h"]))
        XCTAssertFalse(CommandHelp.wantsHelp(["tab_1", "--", "--help"]))
        XCTAssertFalse(CommandHelp.wantsHelp(["tab_1", "--helpful"]))
        // Help as the value of an option, or as text a command types or runs, is not a request for help.
        XCTAssertFalse(CommandHelp.wantsHelp(["tab_1", "--message", "-h"], command: "show"))
        XCTAssertTrue(CommandHelp.wantsHelp(["tab_1", "--message", "Sign in", "-h"], command: "show"))
        XCTAssertFalse(CommandHelp.wantsHelp(["tab_1", "@e1", "-h", "--epoch", "3"], command: "type"))
        XCTAssertFalse(CommandHelp.wantsHelp(["tab_1", "--help"], command: "eval"))
        XCTAssertFalse(CommandHelp.wantsHelp(["search", "--help", "--desktop"], command: "history"))
        XCTAssertTrue(CommandHelp.wantsHelp(["--help"], command: "type"))
        XCTAssertFalse(CommandHelp.wantsHelp(["--json", "-h"], command: "read"))
        XCTAssertTrue(CommandHelp.wantsHelp(["--json", "-h"], command: "presence"))
        XCTAssertFalse(CommandHelp.wantsHelp(["work", "--profile", "--help"], command: "tabs"))
        let help = """
        USAGE:
          vapor-browser <command>

        COMMANDS:
          show <tabId> [--wait]                 Show a window
                                                Second line
          show [tabId] --hide                   Hide windows
          shown                                 Not this one
          handoff wait <tabId>                  Wait
        """
        XCTAssertEqual(CommandHelp.section(for: "show", in: help), """
          show <tabId> [--wait]                 Show a window
                                                Second line
          show [tabId] --hide                   Hide windows
        """)
        XCTAssertNil(CommandHelp.section(for: "frobnicate", in: help))
    }

    // MARK: Protocol and MCP

    func testNewCommandsRoundTripAndMapToTools() throws {
        for command: DaemonCommand in [
            .presentWindow(tabId: "tab_1", message: nil, claim: true, now: false),
            .awaitHandoff(tabId: "tab_1", token: nil, timeoutSecs: 25),
            .presence,
            .listWindows,
        ] {
            XCTAssertEqual(try JSONDecoder().decode(DaemonCommand.self, from: JSONEncoder().encode(command)), command)
        }
        XCTAssertEqual(PresentationCommand.allCases.map(\.toolName), ["browser_presence", "browser_windows", "browser_await_handoff"])
        XCTAssertEqual(try PresentationCommand.presence.command([:]), .presence)
        XCTAssertEqual(try PresentationCommand.awaitHandoff.command(["tabId": .string("tab_1")]),
                       .awaitHandoff(tabId: "tab_1", token: nil, timeoutSecs: 25))
        XCTAssertThrowsError(try PresentationCommand.awaitHandoff.command(["tabId": .string("tab_1"), "timeout": .int(51)]))
        XCTAssertThrowsError(try PresentationCommand.awaitHandoff.command(["tabId": .string("tab_1"), "waitToken": .string("x")]))
        XCTAssertThrowsError(try PresentationCommand.windows.command(["profile": .string("work")]))
    }
}
