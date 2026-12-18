// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// The application name WebKit appends to the user agent, so sites see the
/// Safari release that ships the same system WebKit.
///
/// A bare `WKWebView` stops after `(KHTML, like Gecko)`. Sites that gate on a
/// Safari version, such as WhatsApp Web, then refuse the page as an old browser.
public enum BrowserUserAgent {
    /// WebKit has frozen this build token in Safari's user agent since Safari 11.
    static let frozenWebKitBuild = "605.1.15"

    public static let safariInfoPlistPaths = [
        "/Applications/Safari.app/Contents/Info.plist",
        "/System/Cryptexes/App/System/Applications/Safari.app/Contents/Info.plist",
    ]

    /// `Version/<major.minor> Safari/605.1.15`, or nil when no Safari version is known.
    public static func applicationName(
        safariVersion: String? = installedSafariVersion(),
        operatingSystem: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String? {
        guard let version = safariVersion.flatMap(majorMinor) ?? fallbackVersion(operatingSystem) else {
            return nil
        }
        return "Version/\(version) Safari/\(frozenWebKitBuild)"
    }

    /// Reads `CFBundleShortVersionString` from the first Safari bundle found.
    public static func installedSafariVersion(paths: [String] = safariInfoPlistPaths) -> String? {
        for path in paths {
            guard let info = NSDictionary(contentsOfFile: path),
                  let version = info["CFBundleShortVersionString"] as? String
            else { continue }
            return version
        }
        return nil
    }

    /// Keeps `major.minor` from a dotted version and rejects anything else.
    static func majorMinor(_ raw: String) -> String? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard let major = parts.first, isNumber(major) else { return nil }
        guard parts.count > 1 else { return "\(major).0" }
        guard isNumber(parts[1]) else { return nil }
        return "\(major).\(parts[1])"
    }

    /// From macOS 26, Safari's version number matches the system's.
    static func fallbackVersion(_ os: OperatingSystemVersion) -> String? {
        guard os.majorVersion >= 26 else { return nil }
        return "\(os.majorVersion).\(os.minorVersion)"
    }

    private static func isNumber(_ text: Substring) -> Bool {
        !text.isEmpty && text.count <= 4 && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
