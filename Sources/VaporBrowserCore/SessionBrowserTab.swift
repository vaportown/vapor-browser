// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

public struct SessionBrowserSelection: Codable, Equatable, Sendable {
    public let id: String
    public let element: BrowserPickedElement

    public init(
        id: String,
        element: BrowserPickedElement
    ) {
        self.id = id
        self.element = element
    }
}

public struct SessionBrowserTab: Codable, Equatable, Sendable, Identifiable {
    public let tabId: String
    public let link: BrowserSessionLink
    public let documentId: String
    public let origin: String
    public let profile: String
    public let requestId: String?
    public let requestKind: String?
    public let canPick: Bool
    public let canPreview: Bool
    public let selection: SessionBrowserSelection?

    public init(
        tabId: String,
        link: BrowserSessionLink,
        documentId: String,
        origin: String,
        profile: String,
        requestId: String? = nil,
        requestKind: String? = nil,
        canPick: Bool,
        canPreview: Bool,
        selection: SessionBrowserSelection? = nil
    ) {
        self.tabId = tabId
        self.link = link
        self.documentId = documentId
        self.origin = origin
        self.profile = profile
        self.requestId = requestId
        self.requestKind = requestKind
        self.canPick = canPick
        self.canPreview = canPreview
        self.selection = selection
    }

    public var id: String { tabId }
}

public struct SessionBrowserResult: Codable, Equatable, Sendable {
    public let tab: SessionBrowserTab
    public let preview: String?
    public let selectionId: String?

    public init(
        tab: SessionBrowserTab,
        preview: String? = nil,
        selectionId: String? = nil
    ) {
        self.tab = tab
        self.preview = preview
        self.selectionId = selectionId
    }
}
