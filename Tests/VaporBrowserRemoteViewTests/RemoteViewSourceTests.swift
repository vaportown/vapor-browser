// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import XCTest
@testable import VaporBrowserRemoteView

/// The snapshot source's behaviour, without timing. CI only.
// spec: remote-view.source.always-available, remote-view.cost.still-page (not yet in the public spec)
final class RemoteViewSourceTests: ProbeTestCase {
    /// A still page sends no frame after its last one; a change sends one.
    @MainActor
    func testAStillPageSendsNoFrames() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        let tab = ProbeTab(size: CGSize(width: 1280, height: 860), visibility: .hidden)
        defer { tab.close(); servers.stop() }
        try await tab.load(servers, page: "heavy.html")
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
    }

    /// Every probe case is either shown in a snapshot or reported by the view script, so a
    /// viewer can be told what is missing. Presence only; motion is measured separately.
    @MainActor
    func testEveryProbeCaseIsShownOrReported() async throws {
        let servers = try ProbeServers()
        try await servers.start()
        let tab = ProbeTab(size: CGSize(width: 1280, height: 860), visibility: .hidden)
        defer { tab.close(); servers.stop() }
        try await tab.load(servers)
        let expected: [String: (Int, Int, Int)] = ["webgl": (255, 0, 255), "canvas2d": (0, 255, 255), "canvassw": (255, 128, 0),
                                                   "video": (255, 255, 0), "frame": (0, 128, 255)]
        let reportValue = try await tab.webView.evaluateJavaScript("window.__townVaporView.report()", in: nil,
                                                                   contentWorld: RemoteViewPageScript.world)
        let report = reportValue as? [String: Any] ?? [:]
        let reported = Set((report["items"] as? [[String: Any]] ?? []).compactMap { $0["kind"] as? String })
        // The frame and the video load asynchronously.
        _ = await tab.until(3) { (try? await tab.js("probe.results().video") as? String) == "playing" }
        let frame = try await tab.source.frame()
        var cases: [String: Any] = [:]
        for (id, color) in expected {
            let seen = ProbeMarker.color(in: frame, rect: try await tab.rect(of: id))
            let visible = abs(seen.0 - color.0) < 40 && abs(seen.1 - color.1) < 40 && abs(seen.2 - color.2) < 40
            let kind = id == "video" ? "video" : id == "frame" ? "cross_origin_frame" : "canvas"
            XCTAssertTrue(visible || reported.contains(kind), "\(id) is neither shown nor reported")
            cases[id] = ["visible": visible, "reported": reported.contains(kind)]
        }
        QualificationRecord.set("probe_cases_presence", cases)
    }
}
#endif
