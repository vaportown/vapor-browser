#if VAPOR_REMOTE_VIEW_LAB
import Foundation

/// What was measured for the snapshot source on each macOS major version, and the page
/// visibility option a view uses there. `RemoteViewQualificationTests` measures the running
/// macOS and fails when it has no row here or disagrees with its row.
public struct RemoteViewQualification: Equatable, Sendable {
    public enum Visibility: String, Sendable {
        /// The tab window ordered in at a position off every display, with WebKit's window
        /// occlusion detection off, so the page stays visible: animation frames, timers, and
        /// the damage script run.
        case offscreenOrdered
        /// The window stays hidden and each snapshot forces a rendering update. The page is
        /// hidden between frames.
        case hidden
    }

    public let macOSMajor: Int
    public let visibility: Visibility
    /// Animation frames and the damage script run while the window is hidden.
    public let damageScriptRunsHidden: Bool
    /// An ordered-in window off every display counts as occluded, and so hidden, unless
    /// WebKit's private `_windowOcclusionDetectionEnabled` switch is off.
    public let needsOcclusionSwitch: Bool
    /// In-page content a snapshot leaves out: `webgl`, `accelerated_canvas`, `video`, `cross_origin_frame`.
    public let snapshotMisses: Set<String>
    /// The page reports focus only with the key-window override.
    public let needsKeyOverride: Bool
    /// Where the row was measured.
    public let measuredOn: String

    public static let table: [RemoteViewQualification] = [
        RemoteViewQualification(macOSMajor: 26, visibility: .offscreenOrdered, damageScriptRunsHidden: false,
                                needsOcclusionSwitch: true, snapshotMisses: [], needsKeyOverride: true,
                                measuredOn: "Apple M1 virtual machine in CI, macOS 26.7.2"),
        RemoteViewQualification(macOSMajor: 27, visibility: .offscreenOrdered, damageScriptRunsHidden: false,
                                needsOcclusionSwitch: true, snapshotMisses: [], needsKeyOverride: true, measuredOn: "Apple M5 Max, macOS 27.2.1"),
    ]

    public static func row(forMajor major: Int) -> RemoteViewQualification? {
        table.first { $0.macOSMajor == major }
    }
}
#endif
