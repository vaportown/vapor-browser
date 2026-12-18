// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import Foundation
import VaporBrowserCore

#if !VAPOR_BROWSER_PRIVATE_WATCH
/// The daemon's update mode from the environment, `~/.config/vapor/config.toml`, and where the bundle lives.
func currentUpdateMode() -> (UpdateMode, String?) {
    let env = ProcessInfo.processInfo.environment
    let toml = try? String(contentsOf: UpdateSettings.configFileURL(env: env), encoding: .utf8)
    return UpdateSettings.mode(
        env: env,
        configTOML: toml,
        embeddedInAnotherApp: BundlePlacement.isEmbeddedInAnotherApp(bundlePath: Bundle.main.bundleURL.path)
    )
}

/// The version of the bundle on disk now, read fresh from its Info.plist (not the cached
/// `Bundle.main` dictionary). Nil outside an app bundle.
func installedBundleVersion() -> String? {
    let bundleURL = Bundle.main.bundleURL
    guard bundleURL.pathExtension == "app" else { return nil }
    let plist = bundleURL.appendingPathComponent("Contents/Info.plist")
    guard let dictionary = NSDictionary(contentsOf: plist) else { return nil }
    return dictionary["CFBundleShortVersionString"] as? String
}

/// Every 15 seconds, records whether the service is idle (no open tab, no open request, no
/// desktop window). Sparkle installs only after a minute of that, and the LaunchAgent's own job
/// also exits into a newer copy installed on disk under the same rule, so launchd starts it. A
/// daemon a CLI command started is not restarted by launchd and never exits for this.
@MainActor
final class ServiceRestartWatcher {
    private let managedByLaunchd: Bool
    private let isIdleNow: @MainActor () -> Bool
    private let decide: @MainActor (UInt64) -> ServiceRestartPolicy.Decision
    private let restart: @MainActor () -> Void
    private var tracker = ServiceIdleTracker()
    private var timer: Timer?
    private var loggedWait: String?

    init(managedByLaunchd: Bool,
         isIdleNow: @escaping @MainActor () -> Bool,
         decide: @escaping @MainActor (UInt64) -> ServiceRestartPolicy.Decision,
         restart: @escaping @MainActor () -> Void) {
        self.managedByLaunchd = managedByLaunchd
        self.isIdleNow = isIdleNow
        self.decide = decide
        self.restart = restart
    }

    private static var nowMs: UInt64 { UInt64(max(0, Date().timeIntervalSince1970 * 1000)) }

    /// How long the service has been idle, checked again now.
    var idleForMs: UInt64 {
        tracker.observe(idle: isIdleNow(), nowMs: Self.nowMs)
        return tracker.idleForMs(nowMs: Self.nowMs)
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: ServiceRestartPolicy.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        let idle = idleForMs
        guard managedByLaunchd else { return }
        switch decide(idle) {
        case .none:
            loggedWait = nil
        case .waitForIdle(let version):
            if loggedWait != version {
                logStderr("Version \(version) is installed; restarting into it after a minute with no open tab or request.")
                loggedWait = version
            }
        case .restart(let version):
            timer?.invalidate()
            timer = nil
            logStderr("Restarting into installed version \(version) (running \(VaporBrowserVersion.current)); launchd starts it.")
            restart()
        }
    }
}
#endif
