// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

// MARK: - Presentation policy

/// How Browser puts a handoff window in front of the person.
public enum PresentationDecision: Equatable, Sendable {
    /// Bring the window forward and give it keyboard focus.
    case activate
    /// Show the window above other apps without taking keyboard focus.
    case showWithoutFocus(String)
    /// Open the window behind the active app and bounce the Dock icon once.
    /// Used during a call or a screen share, including one in a meeting app that Browser cannot see,
    /// so a sign-in page never appears on a screen other people are watching.
    case showBehind(String)
    /// Keep the request pending until the person unlocks or wakes the Mac.
    case waitForReturn(String)
    /// Keep the request pending until the person pauses typing in another app.
    case waitForTypingPause(String)
    /// Keep the request pending while another agent holds the person's attention in vapord.
    case waitForTurn(String)
}

public struct PresentationPolicy: Equatable, Sendable {
    /// A key press this recent counts as typing in progress.
    public var typingPauseSeconds: Double
    /// After this long, stop waiting for a pause and show the window without focus.
    public var typingWaitLimitSeconds: Double

    public init(typingPauseSeconds: Double = 1.5, typingWaitLimitSeconds: Double = 8) {
        self.typingPauseSeconds = typingPauseSeconds
        self.typingWaitLimitSeconds = typingWaitLimitSeconds
    }

    /// - Parameters:
    ///   - now: The agent passed `--now`: present at once and take focus.
    ///   - browserIsActive: Vapor Browser is already the frontmost app, so focus stays where the person is looking.
    ///   - typingWaited: How long this request has already waited for a typing pause.
    public func decide(_ report: PresenceReport, now: Bool, browserIsActive: Bool, typingWaited: Double) -> PresentationDecision {
        if now { return .activate }
        // Without a GUI session reading there is nothing to defer to.
        guard report.facts.available, let state = report.state else { return .activate }
        if state == .away { return .waitForReturn(report.reason) }
        // A camera, microphone, or screen share may mean a meeting app is sharing the screen.
        if state == .call { return .showBehind(report.reason) }
        guard let keyIdle = report.facts.keyIdleSeconds else { return .showWithoutFocus("key idle time unknown") }
        // Typing in another Vapor Browser window counts too: taking focus would send keys to the wrong page.
        if keyIdle < typingPauseSeconds {
            let place = browserIsActive ? "another window" : "another app"
            if typingWaited >= typingWaitLimitSeconds {
                return .showWithoutFocus("typing in \(place)")
            }
            return .waitForTypingPause("typing in \(place)")
        }
        if browserIsActive { return .activate }
        if state == .video { return .showWithoutFocus(report.reason) }
        return .activate
    }
}

/// What happened to a request to show a window, as `show`, `login`, and `windows` report it.
public struct PresentationOutcome: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case shown
        case shownWithoutFocus
        case shownBehind
        case waitingForReturn
        case waitingForTypingPause
        case waitingForTurn
    }

    public var mode: Mode
    /// Why Browser chose this mode, for example `screen locked`.
    public var reason: String?
    /// The presence state when Browser decided.
    public var presence: PresenceState?

    public init(mode: Mode, reason: String? = nil, presence: PresenceState? = nil) {
        self.mode = mode
        self.reason = reason
        self.presence = presence
    }

    public init(_ decision: PresentationDecision, presence: PresenceState?) {
        switch decision {
        case .activate: self.init(mode: .shown, presence: presence)
        case .showWithoutFocus(let reason): self.init(mode: .shownWithoutFocus, reason: reason, presence: presence)
        case .showBehind(let reason): self.init(mode: .shownBehind, reason: reason, presence: presence)
        case .waitForReturn(let reason): self.init(mode: .waitingForReturn, reason: reason, presence: presence)
        case .waitForTypingPause(let reason): self.init(mode: .waitingForTypingPause, reason: reason, presence: presence)
        case .waitForTurn(let reason): self.init(mode: .waitingForTurn, reason: reason, presence: presence)
        }
    }

    public var isPending: Bool { mode == .waitingForReturn || mode == .waitingForTypingPause || mode == .waitingForTurn }

    /// One sentence for a person reading the CLI's standard error.
    public var summary: String {
        switch mode {
        case .shown: return "Showed the window."
        case .shownWithoutFocus:
            return "Showed the window without taking keyboard focus (\(reason ?? "the person is busy")). Pass --now to take focus."
        case .shownBehind:
            return "Opened the window behind the active app and bounced the Dock icon (\(reason ?? "call or screen sharing")). Pass --now to bring it forward."
        case .waitingForReturn:
            return "The person is away (\(reason ?? "screen locked")). Browser will show the window when they return. The request stays open."
        case .waitingForTypingPause:
            return "The person is \(reason ?? "typing"). Browser will show the window after a short pause."
        case .waitingForTurn:
            return "Another agent has the person's attention (\(reason ?? "in line")). Browser will show the window when it is done."
        }
    }
}

/// The daemon's reply to `presentWindow`.
public struct PresentReply: Codable, Equatable, Sendable {
    public var message: String
    public var tabId: String
    public var profile: String
    public var presentation: PresentationOutcome
    /// Identifies this presentation. Pass it to `awaitHandoff` so a restarted daemon that reuses the
    /// tab ID cannot answer for a different request.
    public var waitToken: String
    /// The durable request ID of a persistent-profile handoff, when there is one.
    public var requestId: String?

    public init(message: String, tabId: String, profile: String, presentation: PresentationOutcome, waitToken: String, requestId: String? = nil) {
        self.message = message
        self.tabId = tabId
        self.profile = profile
        self.presentation = presentation
        self.waitToken = waitToken
        self.requestId = requestId
    }
}

/// One answer to `awaitHandoff`: still waiting, or finished.
public struct HandoffPoll: Codable, Equatable, Sendable {
    /// `needsYou`, `done`, or `cancelled`.
    public var status: String
    public var tabId: String
    public var url: String
    public var title: String
    /// Set while the window is waiting for the person or was shown without focus.
    public var presentation: PresentationOutcome?

    /// A pending reply binds later polls when the caller omitted a token.
    public var waitToken: String?

    public init(status: String, tabId: String, url: String, title: String, presentation: PresentationOutcome? = nil,
                waitToken: String? = nil) {
        self.status = status
        self.tabId = tabId
        self.url = url
        self.title = title
        self.presentation = presentation
        self.waitToken = waitToken
    }
}

/// An agent tab's window, as `vapor-browser windows` lists it.
public struct BrowserWindowInfo: Codable, Equatable, Sendable {
    public var tabId: String
    public var profile: String
    public var url: String
    public var title: String
    public var visible: Bool
    public var minimized: Bool
    /// The window has keyboard focus and Vapor Browser is the active app.
    public var frontmost: Bool
    /// `needsYou` while a handoff waits for the person, `returned` after Return to agent, else nil.
    public var handoff: String?
    /// Set while the window waits for the person to return or pause typing.
    public var presentation: PresentationOutcome?

    public init(tabId: String, profile: String, url: String, title: String, visible: Bool, minimized: Bool,
                frontmost: Bool, handoff: String? = nil, presentation: PresentationOutcome? = nil) {
        self.tabId = tabId
        self.profile = profile
        self.url = url
        self.title = title
        self.visible = visible
        self.minimized = minimized
        self.frontmost = frontmost
        self.handoff = handoff
        self.presentation = presentation
    }
}

// MARK: - Window placement

public enum WindowPlacement {
    /// Where to put a handoff window: on the screen with the pointer, inside its visible area.
    /// A window that already sits mostly on that screen keeps its place, shrunk to fit when needed.
    /// - Parameters:
    ///   - current: The window frame now.
    ///   - screens: Each screen's visible frame (menu bar and Dock excluded).
    ///   - pointer: The mouse location in the same coordinates.
    public static func frame(current: CGRect, screens: [CGRect], pointer: CGPoint,
                             minimumSize: CGSize, preferredSize: CGSize) -> CGRect {
        guard let target = screens.first(where: { $0.contains(pointer) }) ?? screens.first,
              target.width > 0, target.height > 0 else { return current }
        let maxSize = CGSize(width: target.width, height: target.height)
        func clamp(_ size: CGSize) -> CGSize {
            CGSize(width: min(max(size.width, minimumSize.width), maxSize.width),
                   height: min(max(size.height, minimumSize.height), maxSize.height))
        }
        let overlap = current.intersection(target)
        let area = current.width * current.height
        if !overlap.isNull, area > 0, overlap.width * overlap.height >= area * 0.6 {
            let size = clamp(current.size)
            var origin = current.origin
            origin.x = min(max(origin.x, target.minX), target.maxX - size.width)
            origin.y = min(max(origin.y, target.minY), target.maxY - size.height)
            return CGRect(origin: origin, size: size)
        }
        let usable = current.width >= minimumSize.width && current.height >= minimumSize.height
        let size = clamp(usable ? current.size : preferredSize)
        let origin = CGPoint(x: (target.midX - size.width / 2).rounded(), y: (target.midY - size.height / 2).rounded())
        return CGRect(origin: origin, size: size)
    }
}

// MARK: - Waiting for a handoff

public enum HandoffWaitError: Error, LocalizedError, Equatable, Sendable {
    case daemonUnavailable
    /// The daemon answered with an error: the tab closed, the daemon restarted, or another request replaced this one.
    case ended(String)
    case invalidResponse
    /// The daemon predates this command.
    case outdatedDaemon

    public var errorDescription: String? {
        switch self {
        case .daemonUnavailable:
            return "Vapor Browser quit or stopped answering for two minutes while waiting for the person. The handoff window closed with it. Open the page again before asking the person."
        case .outdatedDaemon:
            return DaemonCompatibility.updateMessage
        case .ended(let message):
            return message
        case .invalidResponse:
            return "The Browser daemon returned an invalid handoff response. Update Vapor Browser and retry."
        }
    }
}

/// Waits for a person to finish a handoff with short polls, so a dropped connection, a slow
/// network, or a long wait never ends the wait while the window stays open.
public struct HandoffWait: Sendable {
    /// Each poll asks the daemon to hold the request this long.
    public var pollSeconds: Double
    /// Give up after the daemon is unreachable for this long.
    public var unreachableLimit: TimeInterval

    public init(pollSeconds: Double = 25, unreachableLimit: TimeInterval = 120) {
        self.pollSeconds = pollSeconds
        self.unreachableLimit = unreachableLimit
    }

    /// - Parameters:
    ///   - deadline: Return `needsYou` once this passes. Nil waits until the person finishes.
    ///   - report: Called when the presentation changes, for example when the person returns.
    public func run(
        tabId: String,
        token: String?,
        deadline: Date? = nil,
        alreadyReported: PresentationOutcome? = nil,
        request: (DaemonCommand, TimeInterval) -> Result<DaemonResult, Error>,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        now: () -> Date = Date.init,
        report: (PresentationOutcome) -> Void = { _ in }
    ) -> Result<HandoffResult, HandoffWaitError> {
        var failingSince: Date?
        var delay: TimeInterval = 0.5
        var lastMode = alreadyReported?.mode
        var lastPoll: HandoffPoll?
        var expectedToken = token
        while true {
            var hold = pollSeconds
            if let deadline {
                let remaining = deadline.timeIntervalSince(now())
                if remaining <= 0 {
                    return .success(HandoffResult(status: "needsYou", tabId: tabId, url: lastPoll?.url ?? "", title: lastPoll?.title ?? ""))
                }
                hold = max(0, min(hold, remaining))
            }
            let asked = now()
            switch request(.awaitHandoff(tabId: tabId, token: expectedToken, timeoutSecs: hold), hold + 15) {
            case .failure:
                let start = failingSince ?? now()
                failingSince = start
                if now().timeIntervalSince(start) >= unreachableLimit { return .failure(.daemonUnavailable) }
                sleep(delay)
                delay = min(delay * 2, 5)
            case .success(let reply):
                failingSince = nil
                delay = 0.5
                guard reply.ok else {
                    if DaemonCompatibility.isUnknownCommand(reply.error) { return .failure(.outdatedDaemon) }
                    return .failure(.ended(reply.error ?? "The handoff ended before the person finished."))
                }
                guard let data = reply.data,
                      let bytes = try? JSONEncoder().encode(data),
                      let poll = try? JSONDecoder().decode(HandoffPoll.self, from: bytes),
                      poll.tabId == tabId else { return .failure(.invalidResponse) }
                if let returned = poll.waitToken {
                    guard !returned.isEmpty, expectedToken == nil || expectedToken == returned else {
                        return .failure(.invalidResponse)
                    }
                    expectedToken = returned
                }
                lastPoll = poll
                switch poll.status {
                case "needsYou":
                    if let presentation = poll.presentation, presentation.mode != lastMode {
                        report(presentation)
                        lastMode = presentation.mode
                    }
                    // A daemon that answers without holding the request must not cause a busy loop.
                    if hold > 0.25, now().timeIntervalSince(asked) < 0.25 { sleep(0.25) }
                case "done", "cancelled":
                    return .success(HandoffResult(status: poll.status, tabId: poll.tabId, url: poll.url, title: poll.title))
                default:
                    return .failure(.invalidResponse)
                }
            }
        }
    }
}

extension HandoffWait {
    /// Shows the tab's window, claims its instruction, and waits for the person.
    /// A daemon too old for `presentWindow` gets the single long `showWindow` wait instead.
    public func presentAndWait(
        tabId: String,
        message: String?,
        now: Bool,
        deadline: Date? = nil,
        request: (DaemonCommand, TimeInterval) -> Result<DaemonResult, Error>,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        clock: () -> Date = Date.init,
        report: (PresentationOutcome) -> Void = { _ in }
    ) -> Result<HandoffResult, HandoffWaitError> {
        let reply: DaemonResult
        switch request(.presentWindow(tabId: tabId, message: message, claim: true, now: now), 30) {
        case .failure: return .failure(.daemonUnavailable)
        case .success(let value): reply = value
        }
        if !reply.ok, DaemonCompatibility.isUnknownCommand(reply.error) {
            let limit = deadline.map { max(1, $0.timeIntervalSince(clock())) } ?? 3600
            switch request(.showWindow(tabId: tabId, visible: true, message: message, wait: true), limit) {
            case .failure:
                // The older daemon holds one request; when the caller's deadline ends it, the person may still be working.
                if let deadline, clock() >= deadline { return .success(HandoffResult(status: "needsYou", tabId: tabId, url: "", title: "")) }
                return .failure(.daemonUnavailable)
            case .success(let legacy):
                guard legacy.ok else { return .failure(.ended(legacy.error ?? "Could not complete the handoff.")) }
                guard let data = legacy.data, let bytes = try? JSONEncoder().encode(data),
                      let result = try? JSONDecoder().decode(HandoffResult.self, from: bytes) else { return .failure(.invalidResponse) }
                return .success(result)
            }
        }
        guard reply.ok else { return .failure(.ended(reply.error ?? "Could not show the window.")) }
        guard let data = reply.data, let bytes = try? JSONEncoder().encode(data),
              let shown = try? JSONDecoder().decode(PresentReply.self, from: bytes), shown.tabId == tabId else {
            return .failure(.invalidResponse)
        }
        if shown.presentation.mode != .shown { report(shown.presentation) }
        return run(tabId: tabId, token: shown.waitToken, deadline: deadline, alreadyReported: shown.presentation,
                   request: request, sleep: sleep, now: clock, report: report)
    }
}

// MARK: - CLI arguments

/// `vapor-browser show <tabId> [--message <text>] [--wait [--timeout <seconds>]] [--now]` or `show [tabId] --hide`.
public struct ShowArguments: Equatable, Sendable {
    public var tabId: String?
    public var message: String?
    public var wait: Bool
    public var hide: Bool
    public var now: Bool
    public var timeout: Double?

    public static let usage = "Usage: vapor-browser show <tabId> [--message \"...\"] [--wait [--timeout <seconds>]] [--now] | vapor-browser show [tabId] --hide"

    public init(tabId: String? = nil, message: String? = nil, wait: Bool = false, hide: Bool = false, now: Bool = false, timeout: Double? = nil) {
        self.tabId = tabId
        self.message = message
        self.wait = wait
        self.hide = hide
        self.now = now
        self.timeout = timeout
    }

    public static func parse(_ args: [String]) throws -> ShowArguments {
        var result = ShowArguments()
        var positional: [String] = []
        var index = 0
        func value(_ flag: String, _ inline: String?) throws -> String {
            if let inline { return inline }
            index += 1
            guard index < args.count else { throw WorkflowProblem("\(flag) needs a value. \(usage)") }
            return args[index]
        }
        var seen: Set<String> = []
        while index < args.count {
            let arg = args[index]
            let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let flag = String(parts[0])
            let inline = parts.count == 2 && arg.hasPrefix("--") ? String(parts[1]) : nil
            if arg.hasPrefix("-") && arg != "-" {
                guard seen.insert(flag).inserted else { throw WorkflowProblem("\(flag) appears twice. \(usage)") }
            }
            switch flag {
            case "--url": _ = try value(flag, inline)
            case "--message": result.message = try value(flag, inline)
            case "--timeout":
                guard let seconds = Double(try value(flag, inline)), seconds.isFinite, seconds > 0 else {
                    throw WorkflowProblem("--timeout takes a positive number of seconds. \(usage)")
                }
                result.timeout = seconds
            case "--wait", "--hide", "--now":
                guard inline == nil else { throw WorkflowProblem("\(flag) takes no value. \(usage)") }
                if flag == "--wait" { result.wait = true }
                if flag == "--hide" { result.hide = true }
                if flag == "--now" { result.now = true }
            default:
                if arg.hasPrefix("-") { throw WorkflowProblem("Unknown option \(flag) for show. \(usage)") }
                positional.append(arg)
            }
            index += 1
        }
        guard positional.count <= 1 else { throw WorkflowProblem("show takes one tab ID. \(usage)") }
        result.tabId = positional.first
        if result.hide {
            guard !result.wait, !result.now, result.message == nil, result.timeout == nil else {
                throw WorkflowProblem("--hide takes no other options. \(usage)")
            }
            return result
        }
        guard result.tabId != nil else {
            throw WorkflowProblem("Name the tab to show. Find it with `vapor-browser windows` or `vapor-browser tabs`. \(usage)")
        }
        guard result.timeout == nil || result.wait else { throw WorkflowProblem("--timeout needs --wait. \(usage)") }
        return result
    }
}

/// `vapor-browser handoff wait <tabId> [--token <waitToken>] [--timeout <seconds>]`.
public struct HandoffWaitArguments: Equatable, Sendable {
    public var tabId: String
    public var token: String?
    public var timeout: Double?

    public static let usage = "Usage: vapor-browser handoff wait <tabId> [--token <waitToken>] [--timeout <seconds>]"

    public init(tabId: String, token: String? = nil, timeout: Double? = nil) {
        self.tabId = tabId
        self.token = token
        self.timeout = timeout
    }

    public static func parse(_ args: [String]) throws -> HandoffWaitArguments {
        var tabId: String?
        var token: String?
        var timeout: Double?
        var seen: Set<String> = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let flag = String(parts[0])
            let inline = parts.count == 2 && arg.hasPrefix("--") ? String(parts[1]) : nil
            if ["--url", "--timeout", "--token"].contains(flag) {
                guard seen.insert(flag).inserted else { throw WorkflowProblem("\(flag) appears twice. \(usage)") }
                let value: String
                if let inline { value = inline } else {
                    index += 1
                    guard index < args.count else { throw WorkflowProblem("\(flag) needs a value. \(usage)") }
                    value = args[index]
                }
                if flag == "--timeout" {
                    guard let seconds = Double(value), seconds.isFinite, seconds > 0 else {
                        throw WorkflowProblem("--timeout takes a positive number of seconds. \(usage)")
                    }
                    timeout = seconds
                } else if flag == "--token" {
                    guard UUID(uuidString: value) != nil else {
                        throw WorkflowProblem("--token takes the waitToken that `show` printed. \(usage)")
                    }
                    token = value
                }
            } else if arg.hasPrefix("-") {
                throw WorkflowProblem("Unknown option \(flag) for handoff wait. \(usage)")
            } else if tabId != nil {
                throw WorkflowProblem("handoff wait takes one tab ID. \(usage)")
            } else {
                tabId = arg
            }
            index += 1
        }
        guard let tabId else { throw WorkflowProblem("Name the tab to wait for. \(usage)") }
        return HandoffWaitArguments(tabId: tabId, token: token, timeout: timeout)
    }
}

/// Recognizes a daemon too old for a command this CLI sends.
public enum DaemonCompatibility {
    public static let updateMessage = "The running Vapor Browser is older than this command. Update Vapor Browser, then retry."

    public static func isUnknownCommand(_ error: String?) -> Bool {
        error?.hasPrefix("Invalid DaemonCommand JSON") == true
    }
}

public enum CommandHelp {
    /// Options that take the next argument as their value, across every command.
    public static let valueOptions: Set<String> = [
        "--url", "--daemon-url", "--message", "--profile", "--agent-session", "--reason", "--selector",
        "--max-elements", "--out", "--path", "--epoch", "--direction", "--pages", "--count", "--count-selector",
        "--text", "--timeout", "--token", "--as", "--base", "--limit", "--offset", "--listen", "--max-tabs",
        "--idle-ttl", "--auth-token-file", "--allow-host", "--allow-origin", "--agent", "--binary", "--xy",
    ]

    /// Commands whose positional arguments are free text, such as typed text or a script.
    /// There, `-h` or `--help` asks for help only as the first argument.
    public static let textCommands: Set<String> = ["type", "eval", "press", "history", "run", "read"]

    /// Whether `-h` or `--help` stands where an option goes, before any `--` separator. It does not
    /// count as the value of an option such as `--message`, or as text a command types or runs.
    public static func wantsHelp(_ args: [String], command: String = "") -> Bool {
        if let first = args.first, first == "-h" || first == "--help" { return true }
        if textCommands.contains(command) { return false }
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { return false }
            if arg == "-h" || arg == "--help" { return true }
            // `--json` takes a value only where it carries an object.
            if valueOptions.contains(arg) || (arg == "--json" && (command == "read" || command == "run")) {
                index += 1
            }
            index += 1
        }
        return false
    }

    /// The usage entries in `helpText` for one command, each with its continuation lines.
    /// Entries start `entryIndent` spaces in; deeper lines continue the entry above them.
    public static func section(for command: String, in helpText: String, entryIndent: Int = 2) -> String? {
        let lines = helpText.components(separatedBy: "\n")
        var picked: [String] = []
        var inEntry = false
        for line in lines {
            let indent = line.prefix { $0 == " " }.count
            let body = line.dropFirst(indent)
            if indent == entryIndent, !body.isEmpty {
                inEntry = body == Substring(command) || body.hasPrefix(command + " ")
                if inEntry { picked.append(line) }
            } else if indent > entryIndent, !body.isEmpty, inEntry {
                picked.append(line)
            } else {
                inEntry = false
            }
        }
        return picked.isEmpty ? nil : picked.joined(separator: "\n")
    }
}

// MARK: - MCP tools

/// Presence and window tools. Each maps to one daemon command, so MCP and the CLI share one path.
public enum PresentationCommand: String, CaseIterable, Sendable {
    case presence
    case windows
    case awaitHandoff = "await_handoff"

    public var toolName: String { "browser_" + rawValue }

    public var tool: McpToolDefinition {
        let properties: [String: JSONValue]
        let required: [String]
        let description: String
        switch self {
        case .presence:
            description = "Report whether the person is away, idle, typing, watching video, or on a call, with the readings behind it. Needs no permission. Check it before asking the person for something."
            properties = [:]
            required = []
        case .windows:
            description = "List agent tab windows that are visible, minimized, or waiting to be shown, with profile, focus, and handoff state."
            properties = [:]
            required = []
        case .awaitHandoff:
            description = "Wait up to timeout seconds (default 25, at most 50) for the person to finish a shown handoff. Returns needsYou while waiting, then done or cancelled. Call it again to keep waiting. Pass the waitToken from browser_show_window, so a restarted Browser cannot answer for a different request."
            properties = [
                "tabId": .object(["type": .string("string"), "minLength": .int(1)]),
                "waitToken": .object(["type": .string("string"), "minLength": .int(1)]),
                "timeout": .object(["type": .string("number"), "minimum": .int(0), "maximum": .int(50)]),
            ]
            required = ["tabId"]
        }
        return McpToolDefinition(name: toolName, description: description, inputSchema: .object([
            "type": .string("object"), "properties": .object(properties), "required": .array(required.map(JSONValue.string)),
            "additionalProperties": .bool(false),
        ]))
    }

    public func command(_ args: [String: JSONValue]) throws -> DaemonCommand {
        let allowed = tool.inputSchema["properties"]?.objectValue ?? [:]
        guard args.keys.allSatisfy({ allowed[$0] != nil }) else {
            throw WorkflowProblem("Unrecognized argument for \(toolName).")
        }
        switch self {
        case .presence: return .presence
        case .windows: return .listWindows
        case .awaitHandoff:
            guard let tabId = args["tabId"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !tabId.isEmpty, tabId.utf8.count <= 128 else {
                throw WorkflowProblem("Invalid or missing tabId.")
            }
            let token = args["waitToken"]?.stringValue
            if args["waitToken"] != nil, token.flatMap(UUID.init(uuidString:)) == nil { throw WorkflowProblem("Invalid waitToken.") }
            let timeout = args["timeout"]?.doubleValue ?? 25
            guard timeout.isFinite, (0...50).contains(timeout) else { throw WorkflowProblem("Invalid timeout.") }
            return .awaitHandoff(tabId: tabId, token: token, timeoutSecs: timeout)
        }
    }
}
