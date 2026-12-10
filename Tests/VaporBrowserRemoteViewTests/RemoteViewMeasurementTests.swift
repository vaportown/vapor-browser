// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import AVFoundation
import Carbon
import Darwin
import WebKit
import XCTest
@testable import VaporBrowserRemoteView

/// Measurements for the qualification table, written to the results file. They assert no
/// timing: `scripts/remote-view-measurements.py` runs this class several times in its own CI
/// job, takes the best run of a capability and the worst of a promise, and checks budgets
/// there. Only the table check fails here, when this macOS has no row or a measured fact
/// disagrees with its row. Not part of the required group.
final class RemoteViewMeasurementTests: ProbeTestCase {
    static let tabSize = CGSize(width: 1280, height: 860)
    static let phoneSize = CGSize(width: 402, height: 760)

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard ProbeHost.measures else { throw XCTSkip("measurements run in the measurement job (VAPOR_VIEW_MEASURE=1)") }
    }

    @MainActor
    private func open(_ servers: ProbeServers, size: CGSize = tabSize, scale: CGFloat = 2,
                      visibility: ProbeVisibility = .hidden, page: String = "probe.html",
                      installsViewScript: Bool = true) async throws -> ProbeTab {
        let tab = ProbeTab(size: size, visibility: visibility, scale: scale, installsViewScript: installsViewScript)
        try await tab.load(servers, page: page)
        return tab
    }

    // MARK: Snapshot time

    /// `takeSnapshot` time (paint, then copy into a pixel buffer) at two window sizes, both
    /// scales, on a heavy page, and with the private switch for the record.
    @MainActor
    func testSnapshotTimes() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        defer { servers.stop() }
        var rows: [String: Any] = [:]
        let hidden = try await open(servers)
        defer { hidden.close() }
        hidden.source.scale = 1
        rows["probe_tab_1x_hidden"] = try await snapshotTimes(hidden)
        hidden.source.scale = 2
        rows["probe_tab_2x_hidden"] = try await snapshotTimes(hidden)
        hidden.resize(to: Self.phoneSize)
        rows["probe_phone_2x_hidden"] = try await snapshotTimes(hidden)
        hidden.resize(to: Self.tabSize)
        try await hidden.load(servers, page: "heavy.html")
        rows["heavy_tab_2x_hidden"] = try await snapshotTimes(hidden)
        let offscreen = try await open(servers, visibility: .offscreen)
        defer { offscreen.close() }
        rows["probe_tab_2x_offscreen_switch"] = try await snapshotTimes(offscreen)
        QualificationRecord.set("snapshot_ms", rows)
    }

    @MainActor
    private func snapshotTimes(_ tab: ProbeTab) async throws -> [String: Any] {
        _ = try await tab.source.frame()
        _ = try await tab.source.frame()
        var paint: [Double] = [], copy: [Double] = [], total: [Double] = []
        var pixels = CGSize.zero
        for _ in 0..<64 {
            let frame = try await tab.source.frame()
            paint.append(frame.paintSeconds)
            copy.append(frame.copySeconds)
            total.append(frame.paintSeconds + frame.copySeconds)
            pixels = frame.pixelSize
        }
        return [
            "pixels": "\(Int(pixels.width))x\(Int(pixels.height))", "samples": total.count,
            "paint_p50": QualificationRecord.percentile(paint, 0.5), "copy_p50": QualificationRecord.percentile(copy, 0.5),
            "total_p50": QualificationRecord.percentile(total, 0.5), "total_p95": QualificationRecord.percentile(total, 0.95),
        ]
    }

    // MARK: Sustained rate, encode, and CPU

    /// Frames a second with each snapshot encoded, back to back for 3 s, at full tab size at
    /// 2x and 1x and at the phone's size at 2x; then host CPU at a paced 15 frames a second
    /// for 5 s at 2x and 1x, with the frames each run delivered.
    @MainActor
    func testSustainedRateEncodeAndCPU() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        defer { servers.stop() }
        var rows: [String: Any] = [:]
        let tab = try await open(servers)
        defer { tab.close() }
        rows["cpu_at_15fps_tab_2x"] = try await paced(tab, rate: 15, seconds: 5)
        tab.source.scale = 1
        rows["cpu_at_15fps_tab_1x"] = try await paced(tab, rate: 15, seconds: 5)
        rows["tab_1x"] = try await sustained(tab)
        tab.source.scale = 2
        rows["tab_2x"] = try await sustained(tab)
        tab.resize(to: Self.phoneSize)
        rows["phone_2x"] = try await sustained(tab)
        QualificationRecord.set("sustained", rows)
    }

    @MainActor
    private func sustained(_ tab: ProbeTab) async throws -> [String: Any] {
        let first = try await tab.source.frame()
        let encoder = try RemoteViewEncoder(width: Int(first.pixelSize.width), height: Int(first.pixelSize.height))
        _ = try encoder.encode(first.pixelBuffer, forceKeyframe: true)
        var encode: [Double] = [], bytes = 0, frames = 0
        let started = Date()
        while Date().timeIntervalSince(started) < 3 {
            let frame = try await tab.source.frame()
            let output = try encoder.encode(frame.pixelBuffer)
            encode.append(output.seconds)
            bytes += output.bytes
            frames += 1
        }
        let elapsed = Date().timeIntervalSince(started)
        return [
            "fps": (Double(frames) / elapsed * 10).rounded() / 10, "frames": frames,
            "pixels": "\(Int(first.pixelSize.width))x\(Int(first.pixelSize.height))",
            "encode_p50": QualificationRecord.percentile(encode, 0.5), "encode_p95": QualificationRecord.percentile(encode, 0.95),
            "encoder_hardware": encoder.usesHardware, "mbps": (Double(bytes * 8) / elapsed / 1e6 * 10).rounded() / 10,
        ]
    }

    @MainActor
    private func paced(_ tab: ProbeTab, rate: Double, seconds: Double) async throws -> [String: Any] {
        let first = try await tab.source.frame()
        let encoder = try RemoteViewEncoder(width: Int(first.pixelSize.width), height: Int(first.pixelSize.height))
        let processes = ProcessCPU.processes(of: tab.webView)
        let before = processes.mapValues(ProcessCPU.seconds)
        let started = Date()
        var frames = 0
        while Date().timeIntervalSince(started) < seconds {
            let due = started.addingTimeInterval(Double(frames) / rate)
            let wait = due.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            let frame = try await tab.source.frame()
            _ = try encoder.encode(frame.pixelBuffer)
            frames += 1
        }
        let elapsed = Date().timeIntervalSince(started)
        var row: [String: Any] = ["frames": frames, "target_frames": Int(rate * seconds),
                                  "fps": (Double(frames) / elapsed * 10).rounded() / 10]
        var total = 0.0
        for (name, pid) in processes {
            let used = ProcessCPU.seconds(pid) - (before[name] ?? 0)
            row["\(name)_pct"] = (used / elapsed * 1000).rounded() / 10
            total += used
        }
        row["total_pct"] = (total / elapsed * 1000).rounded() / 10
        row["cpu_ms_per_frame"] = frames > 0 ? (total / Double(frames) * 10_000).rounded() / 10 : -1
        return row
    }

    // MARK: Input to marker

    /// From a text or pointer input to the first snapshot whose marker shows it, in the
    /// hidden window (B1), the invisible window on the display (B3), and with the private
    /// switch for the record.
    @MainActor
    func testInputToMarker() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        defer { servers.stop() }
        var rows: [String: Any] = [:]
        for visibility in [ProbeVisibility.hidden, .invisibleOnScreen, .offscreen] {
            rows[visibility.rawValue] = try await inputToMarker(servers, visibility: visibility)
        }
        QualificationRecord.set("input_to_marker_ms", rows)
    }

    @MainActor
    private func inputToMarker(_ servers: ProbeServers, visibility: ProbeVisibility) async throws -> [String: Any] {
        let tab = try await open(servers, visibility: visibility)
        defer { tab.close() }
        try await tab.click("text")
        _ = try await tab.until { try await tab.js("document.activeElement.id") as? String == "text" }
        let panel = try await tab.center(of: "panel")
        // One script call before the samples: a hidden page runs script late, and each
        // sample adds exactly one to the marker, so the expected value is counted here.
        var expected = try await tab.seq()
        var text: [Double] = [], pointer: [Double] = [], missed = 0
        let count = 32
        for sample in 0..<(count * 2) {
            let isText = sample < count
            expected = (expected + 1) & 0xffff
            let started = DispatchTime.now().uptimeNanoseconds
            if isText {
                tab.injector.send(.text("x"))
            } else {
                tab.injector.send(.pointer(x: panel.x, y: panel.y, button: 0, modifiers: [], phase: .down, clickCount: 1, epoch: 1))
            }
            var shown = false
            for _ in 1...60 {
                let frame = try await tab.source.frame()
                if ProbeMarker.decode(frame) == expected {
                    let seconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
                    if isText { text.append(seconds) } else { pointer.append(seconds) }
                    shown = true
                    break
                }
            }
            if !shown { missed += 1 }
            if !isText {
                tab.injector.send(.pointer(x: panel.x, y: panel.y, button: 0, modifiers: [], phase: .up, clickCount: 1, epoch: 1))
            }
        }
        return [
            "text_p50": QualificationRecord.percentile(text, 0.5), "text_p95": QualificationRecord.percentile(text, 0.95),
            "pointer_p50": QualificationRecord.percentile(pointer, 0.5), "pointer_p95": QualificationRecord.percentile(pointer, 0.95),
            "samples": count * 2, "missed": missed,
        ]
    }

    // MARK: Arrangements, hints, and motion

    /// For each arrangement: whether animation frames and timers run, the damage hint and the
    /// mutation hint after a change the page makes on its own timer, and, on the motion page,
    /// whether WebGL, a large 2D canvas, and an H.264 video show and move across two snapshots.
    @MainActor
    func testArrangementsHintsAndMotion() async throws {
        let video = try await ProbeVideo.make()
        defer { try? FileManager.default.removeItem(at: video) }
        let servers = try ProbeServers(extra: ["motion.mp4": video])
        try await servers.start()
        defer { servers.stop() }
        var rows: [String: Any] = [:]
        for visibility in ProbeVisibility.allCases {
            var row = try await arrangementRow(servers, visibility: visibility)
            row["motion"] = try await motionRow(servers, visibility: visibility)
            rows[visibility.rawValue] = row
        }
        QualificationRecord.set("arrangements", rows)
        try checkTable(rows)
    }

    @MainActor
    private func arrangementRow(_ servers: ProbeServers, visibility: ProbeVisibility) async throws -> [String: Any] {
        let tab = try await open(servers, visibility: visibility)
        defer { tab.close() }
        let start = try await tab.js("probe.counters()") as? [String: Any] ?? [:]
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let end = try await tab.js("probe.counters()") as? [String: Any] ?? [:]
        let raf = (end["raf"] as? Int ?? 0) - (start["raf"] as? Int ?? 0)
        let timeouts = (end["timeouts"] as? Int ?? 0) - (start["timeouts"] as? Int ?? 0)

        // A change the page makes from its own timer, 50 ms after asking.
        func count(_ match: (RemoteViewNotice) -> Bool) -> Int { tab.nativeUI.notices.filter(match).count }
        let isDamage: (RemoteViewNotice) -> Bool = { if case .damage = $0 { true } else { false } }
        let isMutated: (RemoteViewNotice) -> Bool = { $0 == .mutated }
        let damageBefore = count(isDamage), mutatedBefore = count(isMutated)
        try await tab.js("probe.scheduleMutation(50); true")
        var mutatedAt: Double?, damageAt: Double?
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, mutatedAt == nil || damageAt == nil {
            if mutatedAt == nil, count(isMutated) > mutatedBefore { mutatedAt = Date().timeIntervalSince1970 * 1000 }
            if damageAt == nil, count(isDamage) > damageBefore { damageAt = Date().timeIntervalSince1970 * 1000 }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        let pageChanged = (try await tab.js("probe.counters().mutatedAt") as? Double) ?? 0
        func latency(_ at: Double?) -> Double {
            guard let at, pageChanged > 0 else { return -1 }
            return max(0, (at - pageChanged).rounded())
        }
        return [
            "visibility_state": end["visibility"] as? String ?? "", "occlusion_detection_off": tab.occlusionDetectionOff,
            "off_every_display": tab.isOffEveryDisplay,
            "raf_per_s": raf, "timer_10ms_per_s": timeouts,
            "page_changed": pageChanged > 0,
            "damage_hint_ms_after_page_change": latency(damageAt), "mutation_hint_ms_after_page_change": latency(mutatedAt),
        ]
    }

    @MainActor
    private func motionRow(_ servers: ProbeServers, visibility: ProbeVisibility) async throws -> [String: Any] {
        let tab = try await open(servers, visibility: visibility, page: "motion.html")
        defer { tab.close() }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let before = try await tab.js("motion.state()") as? [String: Any] ?? [:]
        let first = try await tab.source.frame()
        try? await Task.sleep(nanoseconds: 500_000_000)
        let second = try await tab.source.frame()
        let after = try await tab.js("motion.state()") as? [String: Any] ?? [:]
        var cases: [String: [String: Any]] = [:]
        for id in ["webgl", "accel", "video"] {
            let rect = try await motionRect(tab, id)
            let a = ProbeMarker.color(in: first, rect: rect), b = ProbeMarker.color(in: second, rect: rect)
            let present = [a, b].contains { $0.0 < 235 || $0.1 < 235 || $0.2 < 235 }
            let moved = abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) > 12
            cases[id] = ["present": present, "moved_between_snapshots": moved, "first": "\(a.0),\(a.1),\(a.2)",
                         "second": "\(b.0),\(b.1),\(b.2)"]
        }
        func delta(_ key: String) -> Double { (after[key] as? Double ?? 0) - (before[key] as? Double ?? 0) }
        return [
            "cases": cases,
            "page_webgl_frames": delta("webglFrames"), "page_canvas_frames": delta("canvasFrames"),
            "video_seconds_advanced": (delta("videoTime") * 100).rounded() / 100,
            "video_ready_state": after["videoReady"] as? Int ?? -1, "video_paused": after["videoPaused"] as? Bool ?? true,
            "video_error": after["videoError"] as? Int ?? 0, "visibility_state": after["visibility"] as? String ?? "",
        ]
    }

    @MainActor
    private func motionRect(_ tab: ProbeTab, _ id: String) async throws -> CGRect {
        let value = try await tab.js("motion.rect('\(id)')")
        let rect = try XCTUnwrap(value as? [Double])
        return CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
    }

    /// The running macOS must have a row in the qualification table, and each fact the row
    /// states must match this run. A `nil` in the row is reported, not checked.
    @MainActor
    private func checkTable(_ rows: [String: Any]) throws {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        func row(_ visibility: ProbeVisibility) -> [String: Any] { rows[visibility.rawValue] as? [String: Any] ?? [:] }
        func live(_ visibility: ProbeVisibility) -> Bool { (row(visibility)["raf_per_s"] as? Int ?? 0) >= 30 }
        let hidden = row(.hidden)
        let names = ["webgl": "webgl", "accel": "accelerated_canvas", "video": "video"]
        let motion = hidden["motion"] as? [String: Any] ?? [:]
        let cases = motion["cases"] as? [String: [String: Any]] ?? [:]
        let misses = Set(names.compactMap { id, name -> String? in
            let result = cases[id] ?? [:]
            return result["present"] as? Bool == true && result["moved_between_snapshots"] as? Bool == true ? nil : name
        })
        let measured: [String: Any] = [
            "macos_major": major,
            "damage_script_runs_hidden": (hidden["damage_hint_ms_after_page_change"] as? Double ?? -1) >= 0,
            "mutation_hints_run_hidden": (hidden["mutation_hint_ms_after_page_change"] as? Double ?? -1) >= 0,
            "private_switch_keeps_page_live": live(.offscreen),
            "invisible_window_keeps_page_live": live(.invisibleOnScreen),
            "inactive_policy_keeps_page_live": live(.hiddenInactivePolicyNone),
            "snapshot_misses_hidden": misses.sorted(),
        ]
        guard let table = RemoteViewQualification.row(forMajor: major) else {
            QualificationRecord.set("table_check", measured.merging(["row": "missing"]) { $1 })
            return XCTFail("macOS \(major) has no row in RemoteViewQualification.table; qualify it and add one")
        }
        var disagreements: [String] = []
        func check<T: Equatable>(_ name: String, _ stated: T?, _ value: T) {
            if let stated, stated != value { disagreements.append("\(name): table \(stated), measured \(value)") }
        }
        check("damageScriptRunsHidden", table.damageScriptRunsHidden, measured["damage_script_runs_hidden"] as? Bool ?? false)
        check("mutationHintsRunHidden", table.mutationHintsRunHidden, measured["mutation_hints_run_hidden"] as? Bool ?? false)
        check("invisibleWindowKeepsPageLive", table.invisibleWindowKeepsPageLive, live(.invisibleOnScreen))
        check("inactivePolicyKeepsPageLive", table.inactivePolicyKeepsPageLive, live(.hiddenInactivePolicyNone))
        check("snapshotMisses", table.snapshotMisses, misses)
        // The private switch is recorded only: it varied between runs on macOS 26.
        QualificationRecord.set("table_check", measured.merging(["disagreements": disagreements]) { $1 })
        XCTAssertEqual(disagreements, [], "the qualification table disagrees with this run")
    }

    // MARK: Host pacing without the page script

    /// The host-paced snapshot source in a hidden page with no view script: changes the page
    /// makes on its own reach a frame through the floor check, a still page sends nothing,
    /// and an input starts a burst.
    @MainActor
    func testHostPacedSnapshotsWithoutThePageScript() async throws {
        let video = try await ProbeVideo.make()
        defer { try? FileManager.default.removeItem(at: video) }
        let servers = try ProbeServers(extra: ["motion.mp4": video])
        try await servers.start()
        defer { servers.stop() }
        var rows: [String: Any] = [:]

        // The countdown changes every 500 ms from the page's own timer.
        let moving = try await open(servers, page: "motion.html", installsViewScript: false)
        defer { moving.close() }
        var pacer = RemoteViewSnapshotPacer(controlling: true)
        var lastHash: UInt64?
        var lastCountdown = try await moving.js("motion.state().countdown") as? Int ?? 0
        var detections: [Double] = [], frames = 0, checks = 0
        let started = Date()
        while Date().timeIntervalSince(started) < 4 {
            let now = Date().timeIntervalSince(started)
            let (at, step) = pacer.next(now: now)
            if at > now { try? await Task.sleep(nanoseconds: UInt64((at - now) * 1e9)) }
            let frame = try await moving.source.frame()
            let hash = SnapshotFrameSource.thumbnailHash(frame.pixelBuffer)
            let changed = hash != lastHash
            lastHash = hash
            if step == .floorCheck { checks += 1 }
            if changed { frames += 1 }
            pacer.took(at: Date().timeIntervalSince(started), step: step, changed: changed)
            let state = try await moving.js("motion.state()") as? [String: Any] ?? [:]
            if let countdown = state["countdown"] as? Int, countdown != lastCountdown, changed,
               let changedAt = state["changedAt"] as? Double {
                detections.append(max(0, Date().timeIntervalSince1970 * 1000 - changedAt))
                lastCountdown = countdown
            }
        }
        rows["unprompted_changes"] = ["detected": detections.count, "frames_sent": frames, "floor_checks": checks,
                                      "detection_ms_p50": QualificationRecord.percentile(detections.map { $0 / 1000 }, 0.5),
                                      "detection_ms_max": QualificationRecord.percentile(detections.map { $0 / 1000 }, 1)]

        // A still page: after its first frame, nothing for 2 s.
        let still = try await open(servers, page: "heavy.html", installsViewScript: false)
        defer { still.close() }
        var stillPacer = RemoteViewSnapshotPacer(controlling: true)
        var stillHash: UInt64?, stillFrames = 0, stillChecks = 0
        let stillStarted = Date()
        while Date().timeIntervalSince(stillStarted) < 2 {
            let now = Date().timeIntervalSince(stillStarted)
            let (at, step) = stillPacer.next(now: now)
            if at > now { try? await Task.sleep(nanoseconds: UInt64((at - now) * 1e9)) }
            let stillFrame = try await still.source.frame()
            let hash = SnapshotFrameSource.thumbnailHash(stillFrame.pixelBuffer)
            let changed = hash != stillHash
            stillHash = hash
            if changed { stillFrames += 1 }
            if step == .floorCheck { stillChecks += 1 }
            stillPacer.took(at: Date().timeIntervalSince(stillStarted), step: step, changed: changed)
        }
        // An input: frames taken in the 300 ms burst it starts.
        let pokedAt = Date().timeIntervalSince(stillStarted)
        stillPacer.poke(at: pokedAt)
        var burstFrames = 0
        while true {
            let now = Date().timeIntervalSince(stillStarted)
            let (at, step) = stillPacer.next(now: now)
            guard step == .frame else { break }
            if at > now { try? await Task.sleep(nanoseconds: UInt64((at - now) * 1e9)) }
            _ = try await still.source.frame()
            burstFrames += 1
            stillPacer.took(at: Date().timeIntervalSince(stillStarted), step: step, changed: false)
        }
        rows["still_page"] = ["frames_sent_after_first": stillFrames - 1, "floor_checks": stillChecks]
        rows["burst_after_input"] = ["frames": burstFrames,
                                     "seconds": ((Date().timeIntervalSince(stillStarted) - pokedAt) * 1000).rounded() / 1000]
        QualificationRecord.set("host_paced", rows)
    }

    // MARK: Secure input

    /// How long secure keyboard input stays on after a password field loses focus, after its
    /// window closes, and after the process that focused it exits.
    @MainActor
    func testSecureInputDuration() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        defer { servers.stop() }
        var row: [String: Any] = ["on_before": IsSecureEventInputEnabled()]
        func waitFor(_ state: Bool, limit: Double = 5) async -> Double {
            let started = Date()
            while Date().timeIntervalSince(started) < limit {
                if IsSecureEventInputEnabled() == state { return (Date().timeIntervalSince(started) * 1000).rounded() }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            return -1
        }
        let tab = try await open(servers)
        defer { tab.close() }
        try await tab.click("password")
        row["on_after_focus_ms"] = await waitFor(true)
        try await tab.click("text")
        row["off_after_blur_ms"] = await waitFor(false)
        try await tab.click("password")
        row["on_after_refocus_ms"] = await waitFor(true)
        tab.close()
        row["off_after_close_ms"] = await waitFor(false)

        // A second process focuses a password field and exits without closing anything.
        let ready = FileManager.default.temporaryDirectory.appendingPathComponent("view-secure-\(UUID().uuidString)")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        child.arguments = ["xctest", "-XCTest", "VaporBrowserRemoteViewTests.RemoteViewSecureInputChild/testFocusAPasswordFieldThenExit",
                           Bundle(for: RemoteViewSecureInputChild.self).bundlePath]
        var environment = ProcessInfo.processInfo.environment
        environment["VAPOR_VIEW_SECURE_CHILD"] = ready.path
        environment["VAPOR_VIEW_RESULTS"] = ready.path + ".json"
        child.environment = environment
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        let deadline = Date().addingTimeInterval(30)
        while child.isRunning, Date() < deadline { try? await Task.sleep(nanoseconds: 2_000_000) }
        if child.isRunning { child.terminate() }
        let exited = Date()
        let childState = (try? String(contentsOf: ready, encoding: .utf8)) ?? "none"
        var off: Double = -1
        while Date().timeIntervalSince(exited) < 5 {
            if !IsSecureEventInputEnabled() { off = (Date().timeIntervalSince(exited) * 1000).rounded(); break }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        row["child_secure_input_before_exit"] = childState
        row["off_after_child_exit_ms"] = off
        try? FileManager.default.removeItem(at: ready)
        try? FileManager.default.removeItem(atPath: ready.path + ".json")
        QualificationRecord.set("secure_input", row)
    }
}

/// Run by `testSecureInputDuration` in a second process: focuses a password field, writes
/// whether secure input came on, and exits without cleanup. Skipped otherwise.
final class RemoteViewSecureInputChild: ProbeTestCase {
    @MainActor
    func testFocusAPasswordFieldThenExit() async throws {
        guard let ready = ProcessInfo.processInfo.environment["VAPOR_VIEW_SECURE_CHILD"] else {
            throw XCTSkip("run only as the secure input measurement's second process")
        }
        let servers = try ProbeServers()
        try await servers.start()
        let tab = ProbeTab(size: CGSize(width: 1280, height: 860), visibility: .hidden)
        try await tab.load(servers)
        try await tab.click("password")
        let on = await tab.until(5) { IsSecureEventInputEnabled() }
        try? Data((on ? "on" : "off").utf8).write(to: URL(fileURLWithPath: ready))
        exit(0)
    }
}

/// An H.264 file for the motion probe: 3 s at 30 frames a second, the colour cycling and a
/// bar moving, written to the temporary folder.
enum ProbeVideo {
    static func make() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("view-motion-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320,
            kCVPixelBufferHeightKey as String: 240,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for index in 0..<90 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw RemoteViewSourceError.pixelBuffer(kCVReturnError) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            let phase = Double(index) / 90
            let colour = [UInt8(60 + 150 * phase), UInt8(200 - 150 * phase), UInt8(120 + 100 * sin(phase * .pi))]
            let bar = index * 320 / 90
            for y in 0..<240 {
                for x in 0..<320 {
                    let offset = y * row + x * 4
                    let inBar = abs(x - bar) < 16
                    base[offset] = inBar ? 255 : colour[2]
                    base[offset + 1] = inBar ? 255 : colour[1]
                    base[offset + 2] = inBar ? 255 : colour[0]
                    base[offset + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RemoteViewSourceError.noImage }
        return url
    }
}

/// CPU time of this process and of the web view's WebKit processes.
enum ProcessCPU {
    @MainActor
    static func processes(of webView: WKWebView) -> [String: pid_t] {
        var result: [String: pid_t] = ["ui": getpid()]
        // WebKit's process identifiers, read only in this test.
        for (name, key) in [("web_content", "_webProcessIdentifier"), ("gpu", "_gpuProcessIdentifier")]
        where webView.responds(to: NSSelectorFromString(key)) {
            if let pid = (webView.value(forKey: key) as? NSNumber)?.int32Value, pid > 0 { result[name] = pid }
        }
        return result
    }

    static func seconds(_ pid: pid_t) -> Double {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard status == 0 else { return 0 }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return ticks * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }
}
#endif
