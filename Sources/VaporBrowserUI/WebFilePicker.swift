// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import WebKit

/// A website gets file URLs only after the person confirms the macOS picker.
@MainActor
public final class WebFilePicker {
    struct Options: Equatable {
        let origin: String
        let allowsMultipleSelection: Bool
        let allowsDirectories: Bool
    }

    typealias Selection = @MainActor ([URL]?) -> Void
    typealias Dismiss = @MainActor () -> Void
    typealias Presenter = @MainActor (NSWindow, Options, @escaping Selection) -> Dismiss

    private struct Request {
        let id: UUID
        let completion: Selection
        var dismiss: Dismiss?
    }

    private var request: Request?
    private let canPresent: (NSWindow) -> Bool
    private let present: Presenter

    public convenience init() {
        self.init(
            canPresent: {
                $0.isVisible && $0.isKeyWindow && !$0.isMiniaturized
                    && $0.attachedSheet == nil && NSApplication.shared.isActive
            },
            present: Self.presentPanel
        )
    }

    init(canPresent: @escaping (NSWindow) -> Bool, present: @escaping Presenter) {
        self.canPresent = canPresent
        self.present = present
    }

    public func choose(
        for webView: WKWebView,
        parameters: WKOpenPanelParameters,
        frame: WKFrameInfo,
        completion: @escaping @MainActor ([URL]?) -> Void
    ) {
        let origin = frame.securityOrigin
        let scheme = origin.protocol
        guard (scheme == "http" || scheme == "https"), !origin.host.isEmpty, !webView.isHidden else {
            completion(nil)
            return
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = origin.host
        components.port = origin.port == 0 ? nil : origin.port
        guard let site = components.string else {
            completion(nil)
            return
        }
        choose(
            in: webView.window,
            options: Options(
                origin: site,
                allowsMultipleSelection: parameters.allowsMultipleSelection,
                allowsDirectories: parameters.allowsDirectories
            )
        ) { [weak webView] urls in
            completion(webView?.isHidden == false ? urls : nil)
        }
    }

    func choose(in window: NSWindow?, options: Options, completion: @escaping Selection) {
        guard request == nil, let window, canPresent(window) else {
            completion(nil)
            return
        }
        let id = UUID()
        request = Request(id: id, completion: completion, dismiss: nil)
        let dismiss = present(window, options) { [weak self] urls in
            guard let self, let request = self.request, request.id == id else { return }
            self.request = nil
            request.completion(urls)
        }
        if request?.id == id { request?.dismiss = dismiss }
    }

    public func cancel() {
        guard let request else { return }
        self.request = nil
        request.dismiss?()
        request.completion(nil)
    }

    private static func presentPanel(in window: NSWindow, options: Options, completion: @escaping Selection) -> Dismiss {
        let panel = NSOpenPanel()
        let items = options.allowsDirectories ? "folders" : "files"
        panel.message = "Choose \(items) to share with \(options.origin)."
        panel.prompt = "Choose"
        panel.canChooseFiles = !options.allowsDirectories
        panel.canChooseDirectories = options.allowsDirectories
        panel.allowsMultipleSelection = options.allowsMultipleSelection
        panel.beginSheetModal(for: window) { [weak window] response in
            guard response == .OK, let window, window.isVisible, !window.isMiniaturized else {
                completion(nil)
                return
            }
            completion(panel.urls)
        }
        return { [weak window, weak panel] in
            if let window, let panel, window.attachedSheet === panel {
                window.endSheet(panel, returnCode: .cancel)
            }
        }
    }
}
