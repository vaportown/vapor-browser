// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Reads a link a person pasted into the handoff footer, such as a sign-in link from an email.
public enum HandoffLink {
    /// Returns the web address to open, or `nil` when the text is not an `http` or `https` link.
    ///
    /// - Surrounding whitespace and the `<…>` that plain-text email puts around links are removed.
    /// - Text without a scheme, such as `example.com/path`, gets `https://` when it starts with a
    ///   dotted host name. Text with any other scheme (`mailto:`, `javascript:`) is refused.
    /// - A link with a user name or password (`https://site@other.example`) is refused, because
    ///   it can disguise the site it opens.
    /// - The fragment is kept, because sign-in links often carry their one-time code after `#`.
    public static func parse(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<"), text.hasSuffix(">") {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty, text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }

        let candidate: String
        if let scheme = leadingScheme(text) {
            guard scheme == "http" || scheme == "https" else { return nil }
            candidate = text
        } else {
            // Without a scheme, only a dotted host name (optionally with a port) gets https://.
            let host = text.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            let name = host.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
            guard name.contains("."), !name.contains("@") else { return nil }
            candidate = "https://" + text
        }

        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    /// The lowercased scheme when `text` starts with `scheme:`, or `nil`. A host followed by a
    /// port (`example.com:8443`) is not a scheme.
    private static func leadingScheme(_ text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let name = text[..<colon]
        guard let first = name.first, first.isASCII, first.isLetter,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
        else { return nil }
        let rest = text[text.index(after: colon)...]
        // `example.com:8443/path` names a port; a scheme never contains a dot followed by digits only.
        if name.contains("."), let next = rest.first, next.isNumber { return nil }
        return name.lowercased()
    }
}
