// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// The tab can outlive its document, a handoff, and the process reading a
/// selection. A prompt references exactly one document or one confirmed pick.
public struct SessionBrowserDocument: Sendable {
    public private(set) var id = UUID().uuidString
    public private(set) var selection: SessionBrowserSelection?
    public private(set) var pending: String?
    private var forPrompt = false
    private var location: URL?

    public init() {}

    public mutating func leave() {
        self = Self()
    }

    /// Main-frame navigation, including a reload, always calls leave().
    /// Also invalidate on same-document changes such as history.pushState.
    @discardableResult
    public mutating func observe(_ url: URL?) -> Bool {
        guard location != url else { return false }
        leave()
        location = url
        return true
    }

    public mutating func startPick(forPrompt: Bool) -> String {
        let next = UUID().uuidString
        selection = nil
        pending = next
        self.forPrompt = forPrompt
        return next
    }

    @discardableResult
    public mutating func finishPick(_ token: String, _ element: BrowserPickedElement?) -> SessionBrowserSelection? {
        guard pending == token else { return nil }
        pending = nil
        selection = element.map { SessionBrowserSelection(id: token, element: $0) }
        return selection
    }

    /// A slow validation of an older pick cannot withdraw a newer one.
    package mutating func withdraw(_ id: String) {
        if selection?.id == id { selection = nil }
    }

    /// An unsent draft isn't an agent response. A person passes its selection
    /// ID in a prompt. A page attachment alone never includes a draft pick.
    public func context(for reference: String?) -> SessionBrowserSelection? {
        guard let selection else { return nil }
        if let reference { return reference == selection.id ? selection : nil }
        return forPrompt ? nil : selection
    }

    public static func origin(_ address: URL?) -> String? {
        guard let address, BrowserHistoryPrivacy.location(address) != nil,
              var components = URLComponents(url: address, resolvingAgainstBaseURL: false),
              let host = components.host, host.utf8.count <= 253,
              !host.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        components.query = nil
        components.fragment = nil
        components.path = ""
        return components.string
    }
}
