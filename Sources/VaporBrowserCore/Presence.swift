// Copyright 2026 Hraness
// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: MIT
//
// Adapted from vaportown/presence (commit c04010476b9828655ef2486a81a72693bec801ea),
// Sources/PresenceCore/Facts.swift, Classify.swift and VideoFilter.swift.
//
// MIT License
//
// Copyright (c) 2026 Hraness
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import Foundation

/// Raw readings about the person at this Mac. A nil field means its probe did not answer in time.
/// Every reading comes from an API that needs no privacy permission.
public struct PresenceFacts: Codable, Equatable, Sendable {
    /// Whether the GUI (Aqua) session could be read at all.
    public var available: Bool
    public var unavailableReason: String?
    /// Seconds since the last key press, modifier keys included.
    public var keyIdleSeconds: Double?
    /// Seconds since any keyboard, mouse, or trackpad input.
    public var inputIdleSeconds: Double?
    public var locked: Bool?
    /// False when another login has the console through fast user switching.
    public var onConsole: Bool?
    public var displaysOnline: Int?
    public var displaysAwake: Int?
    /// Processes holding the display awake the way a video player does, after filters.
    public var video: [String]?
    public var microphone: Bool?
    public var camera: Bool?
    /// macOS Screen Sharing or Remote Management is serving this Mac.
    public var screenSharing: Bool?

    public init(
        available: Bool = true,
        unavailableReason: String? = nil,
        keyIdleSeconds: Double? = 3_600,
        inputIdleSeconds: Double? = 3_600,
        locked: Bool? = false,
        onConsole: Bool? = true,
        displaysOnline: Int? = 1,
        displaysAwake: Int? = 1,
        video: [String]? = [],
        microphone: Bool? = false,
        camera: Bool? = false,
        screenSharing: Bool? = false
    ) {
        self.available = available
        self.unavailableReason = unavailableReason
        self.keyIdleSeconds = keyIdleSeconds
        self.inputIdleSeconds = inputIdleSeconds
        self.locked = locked
        self.onConsole = onConsole
        self.displaysOnline = displaysOnline
        self.displaysAwake = displaysAwake
        self.video = video
        self.microphone = microphone
        self.camera = camera
        self.screenSharing = screenSharing
    }

    /// Every key is written, with unknown readings as null, so a reader can tell "no" from "unknown".
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(available, forKey: .available)
        try c.encode(unavailableReason, forKey: .unavailableReason)
        try c.encode(keyIdleSeconds.map(Self.rounded), forKey: .keyIdleSeconds)
        try c.encode(inputIdleSeconds.map(Self.rounded), forKey: .inputIdleSeconds)
        try c.encode(locked, forKey: .locked)
        try c.encode(onConsole, forKey: .onConsole)
        try c.encode(displaysOnline, forKey: .displaysOnline)
        try c.encode(displaysAwake, forKey: .displaysAwake)
        try c.encode(video, forKey: .video)
        try c.encode(microphone, forKey: .microphone)
        try c.encode(camera, forKey: .camera)
        try c.encode(screenSharing, forKey: .screenSharing)
    }

    private static func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}

public enum PresenceState: String, Codable, Sendable, CaseIterable {
    /// Screen locked, display asleep, lid closed, or another login at the console.
    case away
    /// Unlocked, with no key pressed for five minutes.
    case idle
    /// A key pressed in the last five minutes.
    case typing
    /// Something holds the display awake, like a video player.
    case video
    /// Camera, microphone, or screen sharing in use.
    case call
}

/// One classified sample.
public struct PresenceReport: Codable, Equatable, Sendable {
    /// Nil only when the GUI session cannot be read.
    public var state: PresenceState?
    /// True for typing, video, and call.
    public var busy: Bool?
    public var reason: String
    public var facts: PresenceFacts

    public init(state: PresenceState?, busy: Bool?, reason: String, facts: PresenceFacts) {
        self.state = state
        self.busy = busy
        self.reason = reason
        self.facts = facts
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(state, forKey: .state)
        try c.encode(busy, forKey: .busy)
        try c.encode(reason, forKey: .reason)
        try c.encode(facts, forKey: .facts)
    }
}

public enum PresenceClassifier {
    public static let keyIdleMinutes: Double = 5

    /// Away beats everything, then calls, then video, then typing.
    /// A reading that is unknown errs toward busy, because interrupting a call is not worth the risk.
    public static func classify(_ facts: PresenceFacts, keyIdleMinutes: Double = keyIdleMinutes) -> PresenceReport {
        func result(_ state: PresenceState, _ reason: String) -> PresenceReport {
            PresenceReport(state: state, busy: state == .typing || state == .video || state == .call, reason: reason, facts: facts)
        }
        guard facts.available else {
            return PresenceReport(state: nil, busy: nil, reason: facts.unavailableReason ?? "GUI session unavailable", facts: facts)
        }
        if facts.locked == true { return result(.away, "screen locked") }
        if facts.onConsole == false { return result(.away, "another login is using this Mac") }
        if facts.displaysOnline == 0 { return result(.away, "lid closed with no display") }
        if facts.displaysAwake == 0 { return result(.away, "display asleep") }
        if facts.camera == true { return result(.call, "camera in use") }
        if facts.camera == nil || facts.microphone == nil {
            return result(.call, "microphone or camera state unknown")
        }
        switch facts.screenSharing {
        case .some(true): return result(.call, "screen sharing")
        case .none: return result(.call, "screen sharing state unknown")
        case .some(false): break
        }
        if facts.microphone == true { return result(.call, "microphone in use") }
        guard let video = facts.video else { return result(.video, "video state unknown") }
        if let first = video.first { return result(.video, "video playing in \(first)") }
        guard let keyIdle = facts.keyIdleSeconds else { return result(.typing, "key idle time unknown") }
        if keyIdle < keyIdleMinutes * 60 { return result(.typing, "typed \(durationText(keyIdle)) ago") }
        return result(.idle, "no key pressed for \(durationText(keyIdle)), no video or call")
    }

    /// `42s`, `7m`, `2h05m`.
    public static func durationText(_ seconds: Double) -> String {
        if seconds < 60 { return "\(Int(max(0, seconds.rounded(.down))))s" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h" + String(format: "%02dm", minutes % 60)
    }
}

/// A power assertion as IOKit reports it, before filtering.
public struct PresencePowerAssertion: Equatable, Sendable {
    public var pid: Int32
    /// IOPM's process name, when it gives one.
    public var process: String?
    /// `AssertType`.
    public var type: String
    /// `AssertionTrueType`, when it differs from `type`.
    public var trueType: String?
    /// `AssertionOnBehalfOfPID`: the process a helper, such as a WebKit media process, holds it for.
    public var onBehalfOf: Int32?
    /// `AssertName`: the reason the owner gave, such as "Vapor Keep unlocked".
    public var name: String?

    public init(pid: Int32, process: String?, type: String, trueType: String? = nil, onBehalfOf: Int32? = nil,
                name: String? = nil) {
        self.pid = pid
        self.process = process
        self.type = type
        self.trueType = trueType
        self.onBehalfOf = onBehalfOf
        self.name = name
    }
}

public struct PresenceProcess: Equatable, Sendable {
    public var name: String
    public var ppid: Int32
    /// The process macOS holds responsible for this one. A WebKit helper started over XPC is a child
    /// of launchd, but the app whose web view started it is responsible for it.
    public var responsible: Int32?

    public init(name: String, ppid: Int32, responsible: Int32? = nil) {
        self.name = name
        self.ppid = ppid
        self.responsible = responsible
    }
}

public enum PresenceVideoFilter {
    /// Utilities that keep the display awake on purpose; never a sign of video. Vapor's Mac app holds
    /// the display on while it keeps the Mac unlocked for agents. The same list as vapord's
    /// (vaportown/vapor `crates/vapor-os/src/presence.rs`).
    public static let keepAwakeProcesses: Set<String> = [
        "Amphetamine", "Amphetamine Enhancer", "caffeinate", "KeepingYouAwake", "Lungo", "powerd", "Theine", "Vapor",
    ]

    /// Vapor's own keep-awake assertions, by the label they carry, whichever process holds them: the
    /// Mac app's "Vapor Keep unlocked" and "Vapor Keep awake", and the "Keep awake while Vapor is
    /// open" reason of the vapor CLI. vapord applies the same rule.
    public static func isVaporKeepAwake(_ label: String) -> Bool {
        label.hasPrefix("Vapor Keep ") || label.contains("while Vapor is open")
    }

    /// Assertions owned by these processes, or their descendants, come from agents and builds.
    public static let agentProcesses: Set<String> = ["claude", "codex", "agy", "cursor-agent", "xcodebuild", "vapor", "vapord"]

    /// Assertion types that keep the display on.
    public static let displaySleepTypes: Set<String> = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]

    /// The names of processes whose display-sleep assertions look like video playback.
    /// `ignoring` removes processes such as Vapor Browser itself, whose own tabs are not the person's video.
    public static func video(
        _ assertions: [PresencePowerAssertion],
        ignoring ignoredPIDs: Set<Int32> = [],
        processInfo: (Int32) -> PresenceProcess?
    ) -> [String] {
        var memo: [Int32: PresenceProcess?] = [:]
        func info(_ pid: Int32) -> PresenceProcess? {
            if let known = memo[pid] { return known }
            let found = processInfo(pid)
            memo[pid] = found
            return found
        }
        var names: [String] = []
        for raw in assertions {
            guard displaySleepTypes.contains(raw.type) || raw.trueType.map(displaySleepTypes.contains) == true,
                  !ignoredPIDs.contains(raw.pid), !raw.onBehalfOf.map(ignoredPIDs.contains).isTrue else { continue }
            if let label = raw.name, isVaporKeepAwake(label) { continue }
            let owner = info(raw.pid)
            // The ignored processes' own WebKit helpers.
            if let responsible = owner?.responsible, responsible != raw.pid, ignoredPIDs.contains(responsible) { continue }
            let name = owner?.name ?? raw.process ?? "pid \(raw.pid)"
            if keepAwakeProcesses.contains(name) || raw.process.map(keepAwakeProcesses.contains) == true { continue }
            var current = raw.pid
            var fromAgent = false
            for _ in 0..<64 where current > 1 {
                guard let record = info(current) else { break }
                if agentProcesses.contains(record.name) { fromAgent = true; break }
                current = record.ppid
            }
            if !fromAgent, !names.contains(name) { names.append(name) }
        }
        return names.sorted()
    }
}

private extension Optional where Wrapped == Bool {
    var isTrue: Bool { self == true }
}
