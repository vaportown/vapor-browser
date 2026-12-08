#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import Darwin
import WebKit
import XCTest
@testable import VaporBrowserRemoteView

/// The measurements that would falsify the design's snapshot targets, and what a snapshot
/// shows of each probe case, written to the qualification results file. Sample counts are
/// small enough for the required test budget; `VAPOR_VIEW_SAMPLES_FACTOR` raises them.
// spec: remote-view.source.always-available, remote-view.cost.still-page (not yet in the public spec)
final class RemoteViewQualificationTests: XCTestCase {
    static let tabSize = CGSize(width: 1280, height: 860)
    static let phoneSize = CGSize(width: 402, height: 760)

    @MainActor
    private func open(_ servers: ProbeServers, size: CGSize = tabSize, scale: CGFloat = 2,
                      visibility: ProbeVisibility = .hidden, page: String = "probe.html") async throws -> ProbeTab {
        let tab = ProbeTab(size: size, visibility: visibility, scale: scale)
        try await tab.load(servers, page: page)
        return tab
    }

    /// `takeSnapshot` time (paint, then copy into a pixel buffer) at two window sizes, both
    /// scales, both visibility options, and on a heavy page. One tab per visibility option,
    /// resized and rescaled between rows, keeps page loads out of the budget.
    @MainActor
    func testSnapshotTimes() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        var rows: [String: Any] = [:]
        let hidden = try await open(servers, visibility: .hidden)
        hidden.source.scale = 1
        rows["probe_tab_1x_hidden"] = try await snapshotTimes(hidden)
        hidden.source.scale = 2
        rows["probe_tab_2x_hidden"] = try await snapshotTimes(hidden)
        hidden.resize(to: Self.phoneSize)
        rows["probe_phone_2x_hidden"] = try await snapshotTimes(hidden)
        hidden.resize(to: Self.tabSize)
        try await hidden.load(servers, page: "heavy.html")
        rows["heavy_tab_2x_hidden"] = try await snapshotTimes(hidden)
        hidden.close()
        let offscreen = try await open(servers, visibility: .offscreen)
        rows["probe_tab_2x_offscreen"] = try await snapshotTimes(offscreen)
        offscreen.close()
        QualificationRecord.set("snapshot_ms", rows)
        servers.stop()
        // The budget applies to the visibility option the qualification table chose for this
        // macOS: a view keeps its page in that state.
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let row = RemoteViewQualification.row(forMajor: major)?.visibility == .hidden ? "probe_tab_2x_hidden" : "probe_tab_2x_offscreen"
        let p50 = try XCTUnwrap((rows[row] as? [String: Any])?["total_p50"] as? Double)
        let budget = try Self.budget("view_snapshot_ms_p50")
        XCTAssertLessThanOrEqual(p50, budget, "takeSnapshot p50 at 2x (\(row)) is over the budget")
    }

    @MainActor
    private func snapshotTimes(_ tab: ProbeTab) async throws -> [String: Any] {
        _ = try await tab.source.frame()
        _ = try await tab.source.frame()
        var paint: [Double] = [], copy: [Double] = [], total: [Double] = []
        var pixels = CGSize.zero
        for _ in 0..<QualificationRecord.samples(16) {
            let frame = try await tab.source.frame()
            paint.append(frame.paintSeconds)
            copy.append(frame.copySeconds)
            total.append(frame.paintSeconds + frame.copySeconds)
            pixels = frame.pixelSize
        }
        return [
            "pixels": "\(Int(pixels.width))x\(Int(pixels.height))", "samples": total.count,
            "paint_p50": QualificationRecord.percentile(paint, 0.5), "paint_p95": QualificationRecord.percentile(paint, 0.95),
            "copy_p50": QualificationRecord.percentile(copy, 0.5),
            "total_p50": QualificationRecord.percentile(total, 0.5), "total_p95": QualificationRecord.percentile(total, 0.95),
        ]
    }

    /// Frames a second when snapshots are taken back to back and each is encoded, at two
    /// window sizes; encode time; and host CPU at a paced 15 frames a second.
    @MainActor
    func testSustainedRateEncodeAndCPU() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        var rows: [String: Any] = [:]
        let tab = try await open(servers, visibility: .offscreen)
        rows["cpu_at_15fps_tab_2x"] = try await paced(tab, rate: 15)
        rows["tab_2x"] = try await sustained(tab)
        tab.resize(to: Self.phoneSize)
        rows["phone_2x"] = try await sustained(tab)
        tab.close()
        QualificationRecord.set("sustained", rows)
        servers.stop()
        let fps = try XCTUnwrap((rows["tab_2x"] as? [String: Any])?["fps"] as? Double)
        XCTAssertGreaterThan(fps, 0)
        let cpu = try XCTUnwrap((rows["cpu_at_15fps_tab_2x"] as? [String: Any])?["total_pct"] as? Double)
        XCTAssertLessThanOrEqual(cpu, try Self.budget("view_snapshot_cpu_pct"), "snapshot source CPU at 15 frames a second is over the budget")
    }

    @MainActor
    private func sustained(_ tab: ProbeTab) async throws -> [String: Any] {
        let first = try await tab.source.frame()
        let encoder = try RemoteViewEncoder(width: Int(first.pixelSize.width), height: Int(first.pixelSize.height))
        _ = try encoder.encode(first.pixelBuffer, forceKeyframe: true)
        var encode: [Double] = [], bytes = 0, frames = 0
        let duration = 1.0 * Double(QualificationRecord.samples(1))
        let started = Date()
        while Date().timeIntervalSince(started) < duration {
            let frame = try await tab.source.frame()
            let output = try encoder.encode(frame.pixelBuffer)
            encode.append(output.seconds)
            bytes += output.bytes
            frames += 1
        }
        let elapsed = Date().timeIntervalSince(started)
        let hardware = encoder.usesHardware
        return [
            "fps": (Double(frames) / elapsed * 10).rounded() / 10, "frames": frames,
            "pixels": "\(Int(first.pixelSize.width))x\(Int(first.pixelSize.height))",
            "encode_p50": QualificationRecord.percentile(encode, 0.5), "encode_p95": QualificationRecord.percentile(encode, 0.95),
            "encoder_hardware": hardware, "mbps": (Double(bytes * 8) / elapsed / 1e6 * 10).rounded() / 10,
        ]
    }

    @MainActor
    private func paced(_ tab: ProbeTab, rate: Double) async throws -> [String: Any] {
        let first = try await tab.source.frame()
        let encoder = try RemoteViewEncoder(width: Int(first.pixelSize.width), height: Int(first.pixelSize.height))
        let processes = ProcessCPU.processes(of: tab.webView)
        let before = processes.mapValues(ProcessCPU.seconds)
        let started = Date()
        var frames = 0
        let duration = 1.0 * Double(QualificationRecord.samples(1))
        while Date().timeIntervalSince(started) < duration {
            let due = started.addingTimeInterval(Double(frames) / rate)
            let wait = due.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            let frame = try await tab.source.frame()
            _ = try encoder.encode(frame.pixelBuffer)
            frames += 1
        }
        let elapsed = Date().timeIntervalSince(started)
        var row: [String: Any] = ["frames": frames]
        var total = 0.0
        for (name, pid) in processes {
            let used = ProcessCPU.seconds(pid) - (before[name] ?? 0)
            row["\(name)_pct"] = (used / elapsed * 1000).rounded() / 10
            total += used
        }
        row["total_pct"] = (total / elapsed * 1000).rounded() / 10
        return row
    }

    /// From a text or pointer input to the first snapshot whose marker shows it.
    @MainActor
    func testInputToMarker() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        var rows: [String: Any] = [:]
        for visibility in [ProbeVisibility.hidden, .offscreen] {
            rows[visibility.rawValue] = try await inputToMarker(servers, visibility: visibility)
        }
        QualificationRecord.set("input_to_marker_ms", rows)
        servers.stop()
    }

    @MainActor
    private func inputToMarker(_ servers: ProbeServers, visibility: ProbeVisibility) async throws -> [String: Any] {
        let tab = try await open(servers, visibility: visibility)
        try await tab.click("text")
        _ = try await tab.until { try await tab.js("document.activeElement.id") as? String == "text" }
        let panel = try await tab.center(of: "panel")
        // One script call before the samples: a hidden page runs script late, and each
        // sample adds exactly one to the marker, so the expected value is counted here.
        var expected = try await tab.seq()
        var text: [Double] = [], pointer: [Double] = [], missed = 0
        let count = QualificationRecord.samples(8)
        for sample in 0..<(count * 2) {
            let isText = sample < count
            expected = (expected + 1) & 0xffff
            let started = DispatchTime.now().uptimeNanoseconds
            if isText {
                tab.injector.send(.text("x"))
            } else {
                // A press on the text panel: one mousedown, then its release.
                tab.injector.send(.pointer(x: panel.x, y: panel.y, button: 0, modifiers: [], phase: .down, clickCount: 1, epoch: 1))
            }
            var shown = false
            for _ in 1...30 {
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
        tab.close()
        return [
            "text_p50": QualificationRecord.percentile(text, 0.5), "text_p95": QualificationRecord.percentile(text, 0.95),
            "pointer_p50": QualificationRecord.percentile(pointer, 0.5), "pointer_p95": QualificationRecord.percentile(pointer, 0.95),
            "samples": count * 2, "missed": missed,
        ]
    }

    /// Whether animation frames, timers, and the damage script run in each visibility option,
    /// and what a snapshot shows of each probe case.
    @MainActor
    func testVisibilityDamageAndProbeCases() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        var rows: [String: Any] = [:]
        for visibility in [ProbeVisibility.hidden, .offscreen, .offscreenOccludable] {
            rows[visibility.rawValue] = try await visibilityRow(servers, visibility: visibility)
        }
        QualificationRecord.set("visibility_and_cases", rows)
        servers.stop()
        try checkTable(rows)
        // Every case must be either visible in a snapshot or reported by the view script,
        // so a viewer can say what is missing.
        for (_, value) in rows {
            let row = try XCTUnwrap(value as? [String: Any])
            let cases = try XCTUnwrap(row["in_page_cases"] as? [String: [String: Any]])
            for (name, result) in cases {
                XCTAssertTrue(result["visible"] as? Bool == true || result["reported"] as? Bool == true, "\(name) is neither shown nor reported")
            }
        }
    }

    /// The running macOS must have a row in the qualification table, and this run must agree with it.
    @MainActor
    private func checkTable(_ rows: [String: Any]) throws {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let hidden = try XCTUnwrap(rows[ProbeVisibility.hidden.rawValue] as? [String: Any])
        let offscreen = try XCTUnwrap(rows[ProbeVisibility.offscreen.rawValue] as? [String: Any])
        let occludable = try XCTUnwrap(rows[ProbeVisibility.offscreenOccludable.rawValue] as? [String: Any])
        let names = ["webgl": "webgl", "canvas2d": "accelerated_canvas", "video": "video", "frame": "cross_origin_frame"]
        func misses(_ row: [String: Any]) -> Set<String> {
            let cases = row["in_page_cases"] as? [String: [String: Any]] ?? [:]
            return Set(names.compactMap { id, name in cases[id]?["visible"] as? Bool == true ? nil : name })
        }
        let measured = (damageHidden: (hidden["damage_hint_ms"] as? Double ?? -1) >= 0,
                        damageOffscreen: (offscreen["damage_hint_ms"] as? Double ?? -1) >= 0,
                        damageOccludable: (occludable["damage_hint_ms"] as? Double ?? -1) >= 0,
                        misses: misses(hidden).union(misses(offscreen)).union(misses(occludable)))
        QualificationRecord.set("table_check", ["macos_major": major, "damage_script_runs_hidden": measured.damageHidden,
                                                "damage_script_runs_offscreen": measured.damageOffscreen,
                                                "damage_script_runs_offscreen_without_switch": measured.damageOccludable,
                                                "snapshot_misses": measured.misses.sorted()])
        guard let row = RemoteViewQualification.row(forMajor: major) else {
            return XCTFail("macOS \(major) has no row in RemoteViewQualification.table; qualify it and add one")
        }
        XCTAssertEqual(row.damageScriptRunsHidden, measured.damageHidden)
        XCTAssertEqual(row.snapshotMisses, measured.misses)
        XCTAssertEqual(row.needsOcclusionSwitch, !measured.damageOccludable)
        if row.visibility == .offscreenOrdered { XCTAssertTrue(measured.damageOffscreen) }
    }

    @MainActor
    private func visibilityRow(_ servers: ProbeServers, visibility: ProbeVisibility) async throws -> [String: Any] {
        let tab = try await open(servers, visibility: visibility)
        let start = try await tab.js("probe.counters()") as? [String: Any] ?? [:]
        try? await Task.sleep(nanoseconds: 500_000_000)
        let end = try await tab.js("probe.counters()") as? [String: Any] ?? [:]
        let raf = (end["raf"] as? Int ?? 0) - (start["raf"] as? Int ?? 0)
        let timeouts = (end["timeouts"] as? Int ?? 0) - (start["timeouts"] as? Int ?? 0)
        let hintsBefore = tab.nativeUI.notices.filter { if case .damage = $0 { true } else { false } }.count
        let mutated = DispatchTime.now().uptimeNanoseconds
        try await tab.js("probe.mutate(); true")
        let hinted = await tab.until(0.5) { tab.nativeUI.notices.filter { if case .damage = $0 { true } else { false } }.count > hintsBefore }
        let hintMs = hinted ? (Double(DispatchTime.now().uptimeNanoseconds - mutated) / 1e5).rounded() / 10 : -1

        // In-page cases: the colour each draws, read from a snapshot.
        let expected: [String: (Int, Int, Int)] = ["webgl": (255, 0, 255), "canvas2d": (0, 255, 255), "canvassw": (255, 128, 0),
                                                   "video": (255, 255, 0), "frame": (0, 128, 255)]
        let reportValue = try await tab.webView.evaluateJavaScript("window.__townVaporView.report()", in: nil,
                                                                   contentWorld: RemoteViewPageScript.world)
        let report = reportValue as? [String: Any] ?? [:]
        let reported = Set((report["items"] as? [[String: Any]] ?? []).compactMap { $0["kind"] as? String })
        let frame = try await tab.source.frame()
        var cases: [String: [String: Any]] = [:]
        for (id, color) in expected {
            let seen = ProbeMarker.color(in: frame, rect: try await tab.rect(of: id))
            let visible = abs(seen.0 - color.0) < 40 && abs(seen.1 - color.1) < 40 && abs(seen.2 - color.2) < 40
            let kind = id == "video" ? "video" : id == "frame" ? "cross_origin_frame" : "canvas"
            cases[id] = ["visible": visible, "seen": "\(seen.0),\(seen.1),\(seen.2)", "reported": reported.contains(kind)]
        }
        let video = try await tab.js("probe.results().video") as? String ?? ""

        // Marked text from an input method is drawn in the page.
        try await tab.click("text")
        _ = try await tab.until { try await tab.js("document.activeElement.id") as? String == "text" }
        // The left of the field, where the text starts.
        let field = try await tab.rect(of: "text")
        let fieldRect = CGRect(x: field.minX, y: field.minY, width: min(80, field.width), height: field.height)
        let empty = try await tab.source.frame()
        tab.injector.send(.compose(text: "かんじ", selected: NSRange(location: 3, length: 0), replacement: nil))
        _ = try await tab.until { try await tab.js("document.getElementById('text').value") as? String == "かんじ" }
        let marked = try await tab.source.frame()
        let markedVisible = ProbeMarker.color(in: empty, rect: fieldRect) != ProbeMarker.color(in: marked, rect: fieldRect)
        tab.injector.send(.commitComposition)

        let sensitive = report["sensitive"] as? Bool ?? false
        tab.close()
        return [
            "visibility_state": end["visibility"] as? String ?? "", "occlusion_detection_off": tab.occlusionDetectionOff,
            "raf_per_s": raf * 2, "timer_10ms_per_s": timeouts * 2, "damage_hint_ms": hintMs,
            "in_page_cases": cases, "video_state": video, "marked_text_visible": markedVisible,
            "page_reported_sensitive": sensitive,
            "outside_the_page": ["select_menu", "date_picker", "colour_panel", "context_menu", "alert_confirm_prompt",
                                 "permission_prompt", "file_panel", "input_method_candidates"],
        ]
    }

    /// A still page sends no frame after its last one; a change sends one.
    @MainActor
    func testAStillPageSendsNoFrames() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        let tab = try await open(servers, page: "heavy.html")
        let first = try await tab.source.frameIfChanged()
        XCTAssertNotNil(first)
        var repeats = 0
        for _ in 0..<3 {
            if try await tab.source.frameIfChanged() != nil { repeats += 1 }
        }
        XCTAssertEqual(repeats, 0, "a still page produced frames")
        try await tab.js("document.querySelector('li').textContent = 'changed row'; true")
        let changed = try await tab.source.frameIfChanged()
        XCTAssertNotNil(changed)
        tab.close()
        servers.stop()
    }

    static func budget(_ key: String) throws -> Double {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("budgets.json"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let budgets = try XCTUnwrap(json["budgets"] as? [String: Any])
        return try XCTUnwrap((budgets[key] as? [String: Any])?["max"] as? Double)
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
