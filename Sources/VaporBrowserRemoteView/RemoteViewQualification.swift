// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import Foundation

/// What was measured for the snapshot source on each macOS major version, and the page
/// arrangement a view uses there. The measurement job (`RemoteViewMeasurementTests`) measures
/// the running macOS and fails when it has no row here or disagrees with a measured value.
/// `nil` means not measured, or not measured reliably.
public struct RemoteViewQualification: Equatable, Sendable {
    public enum Arrangement: String, Sendable {
        /// The tab window stays hidden and the host paces snapshots; each snapshot forces a
        /// rendering update, and the page is hidden between frames. Public API only.
        case hiddenHostPaced
        /// A transparent, click-through window with a point on an awake display, so the page
        /// stays visible. Public API only; used where it qualifies.
        case invisibleOnScreen
    }

    public let macOSMajor: Int
    public let arrangement: Arrangement
    /// Animation frames, and so the damage script's hints, run while the window is hidden.
    public let damageScriptRunsHidden: Bool
    /// The view script's `MutationObserver` hint arrives from a hidden page after a change
    /// the page makes on its own.
    public let mutationHintsRunHidden: Bool?
    /// A window ordered in off every display, with WebKit's private
    /// `_windowOcclusionDetectionEnabled` switch off, keeps animation frames running.
    /// Recorded for the measurement only; no arrangement uses it.
    public let privateSwitchKeepsPageLive: Bool?
    /// A transparent, click-through window on an awake display keeps animation frames running.
    public let invisibleWindowKeepsPageLive: Bool?
    /// `WKPreferences.inactiveSchedulingPolicy = .none` keeps animation frames running in a hidden window.
    public let inactivePolicyKeepsPageLive: Bool?
    /// In-page content a snapshot leaves out or shows still while it moves: `webgl`,
    /// `accelerated_canvas`, `video`, `cross_origin_frame`. `nil` until motion is measured.
    public let snapshotMisses: Set<String>?
    /// The page reports focus only with the key-window override.
    public let needsKeyOverride: Bool
    /// Where the row was measured.
    public let measuredOn: String

    public static let table: [RemoteViewQualification] = [
        // The private switch kept animation frames at 32, 4, 0, 0, and 30 a second across five
        // CI runs, then 28, 50, and 61: not reliable. In a hidden page, content drawn only in
        // animation frames is never drawn, so WebGL and the large canvas are missing there.
        RemoteViewQualification(macOSMajor: 26, arrangement: .hiddenHostPaced, damageScriptRunsHidden: false,
                                mutationHintsRunHidden: true, privateSwitchKeepsPageLive: false,
                                invisibleWindowKeepsPageLive: false, inactivePolicyKeepsPageLive: false,
                                snapshotMisses: ["webgl", "accelerated_canvas"], needsKeyOverride: true,
                                measuredOn: "Apple M1 virtual machine in CI, macOS 26.7.2"),
        RemoteViewQualification(macOSMajor: 27, arrangement: .hiddenHostPaced, damageScriptRunsHidden: false,
                                mutationHintsRunHidden: nil, privateSwitchKeepsPageLive: true,
                                invisibleWindowKeepsPageLive: nil, inactivePolicyKeepsPageLive: nil,
                                snapshotMisses: nil, needsKeyOverride: true, measuredOn: "Apple M5 Max, macOS 27.2.1"),
    ]

    public static func row(forMajor major: Int) -> RemoteViewQualification? {
        table.first { $0.macOSMajor == major }
    }
}
#endif
