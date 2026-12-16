// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// A person approved this description of one element. It carries no input
/// value, markup, page address, snapshot reference, or permission to act.
public struct BrowserPickedElement: Codable, Equatable, Sendable {
    public let tag: String
    public let role: String?
    public let selector: String
    public let label: String?
    public let react: BrowserReactContext?

    // A page can put a name or an entire prompt in a custom tag, attribute, or
    // caption. Use a closed vocabulary at the WebKit boundary and on decode.
    package static let tags = [
        "a", "abbr", "address", "article", "aside", "audio", "b", "blockquote", "body", "button",
        "canvas", "caption", "code", "dd", "details", "dialog", "div", "dl", "dt", "em", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr",
        "i", "img", "label", "legend", "li", "main", "mark", "menu", "nav", "ol", "p", "picture",
        "pre", "section", "small", "span", "strong", "summary", "svg", "table", "tbody", "td", "tfoot",
        "th", "thead", "time", "tr", "ul", "video",
    ]
    package static let roles = [
        "article", "banner", "button", "cell", "checkbox", "columnheader", "dialog", "figure", "grid",
        "heading", "img", "link", "list", "listitem", "main", "menu", "menuitem", "navigation", "radio",
        "region", "row", "status", "switch", "tab", "table", "tablist", "tabpanel", "toolbar", "treeitem",
    ]
    package static let labels = [
        "Add", "Back", "Cancel", "Close", "Continue", "Copy", "Create", "Delete", "Done", "Download",
        "Edit", "Export", "Export CSV", "Export report", "Filter", "Help", "Home", "Import", "Learn more",
        "Menu", "Next", "Open", "Preview", "Previous", "Print", "Publish", "Refresh", "Remove", "Reset",
        "Retry", "Save", "Save changes", "Search", "Send", "Settings", "Share", "Show more", "View details",
    ]
    package static let selectorLimit = 192
    package static let depthLimit = 32

    public init(tag: String, role: String? = nil, selector: String, label: String? = nil,
                react: BrowserReactContext? = nil) throws {
        guard selector.utf8.count <= Self.selectorLimit, tag.utf8.count <= 16,
              role.map({ $0.utf8.count <= 16 && Self.roles.contains($0) }) ?? true,
              label.map({ $0.utf8.count <= 32 && Self.labels.contains($0) }) ?? true,
              label == nil || tag == "button" || tag == "a",
              Self.validPath(selector, tag: tag) else {
            throw WorkflowProblem("Select a visible element on the page.")
        }
        self.tag = tag
        self.role = role
        self.selector = selector
        self.label = label
        self.react = react
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(tag: fields.decode(String.self, forKey: .tag),
                      role: fields.decodeIfPresent(String.self, forKey: .role),
                      selector: fields.decode(String.self, forKey: .selector),
                      label: fields.decodeIfPresent(String.self, forKey: .label),
                      react: fields.decodeIfPresent(BrowserReactContext.self, forKey: .react))
    }

    private static func validPath(_ selector: String, tag: String) -> Bool {
        let parts = selector.split(separator: ">", omittingEmptySubsequences: false)
        guard parts.first == "body", parts.count > 1, parts.count <= depthLimit else { return false }
        var target = ""
        for part in parts.dropFirst() {
            let name = part.prefix { $0 != ":" }
            guard name.isEmpty || tags.contains(String(name)) else { return false }
            if name.count != part.count {
                let index = part.dropFirst(name.count)
                guard index.hasPrefix(":nth-child("), index.hasSuffix(")"),
                      let n = Int(index.dropFirst(11).dropLast()), (1...99999).contains(n),
                      index == ":nth-child(\(n))" else { return false }
            } else if name.isEmpty { return false }
            target = name.isEmpty ? "element" : String(name)
        }
        return tag == target
    }
}
