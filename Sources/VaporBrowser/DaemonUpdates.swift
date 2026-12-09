import AppKit
import Foundation
import VaporBrowserCore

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

/// Once a minute, asks whether a different version is installed on disk and the daemon is idle;
/// if so, stops serving and exits so launchd starts the installed copy. Only the LaunchAgent's
/// own job does this: a daemon a CLI command started is not restarted by launchd.
@MainActor
final class ServiceRestartWatcher {
    private let managedByLaunchd: Bool
    private let decide: @MainActor () -> ServiceRestartPolicy.Decision
    private let restart: @MainActor () -> Void
    private var timer: Timer?
    private var loggedWait: String?

    init(managedByLaunchd: Bool,
         decide: @escaping @MainActor () -> ServiceRestartPolicy.Decision,
         restart: @escaping @MainActor () -> Void) {
        self.managedByLaunchd = managedByLaunchd
        self.decide = decide
        self.restart = restart
    }

    func start() {
        guard managedByLaunchd, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: ServiceRestartPolicy.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        switch decide() {
        case .none:
            loggedWait = nil
        case .waitForIdle(let version):
            if loggedWait != version {
                logStderr("Version \(version) is installed; restarting into it once no tab, window, or request is in use.")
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
