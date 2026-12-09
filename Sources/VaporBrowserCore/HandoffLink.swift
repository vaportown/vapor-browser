import Foundation

/// Reads a link a person pasted into the handoff footer, such as a sign-in link from an email.
public enum HandoffLink {
    /// Returns the web address to open, or `nil` when the text is not an `http` or `https` link.
    /// A bare host such as `example.com/path` gets `https://`. The fragment is kept, because
    /// sign-in links often carry their one-time code after `#`.
    public static func parse(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let lower = text.lowercased()
        let candidate: String
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            candidate = text
        } else if text.contains("://") || lower.hasPrefix("javascript:") || lower.hasPrefix("data:")
                    || lower.hasPrefix("file:") || lower.hasPrefix("about:") {
            return nil
        } else {
            candidate = "https://" + text
        }
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty, host.contains(".") || host == "localhost"
        else { return nil }
        return url
    }
}
