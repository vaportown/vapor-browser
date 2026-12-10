// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

extension WebKitEngine {
    public func browserRead(key: String, request: BrowserRead, recover: Bool) async throws -> BrowserReadReceipt {
        let store = BrowserHistoryStore.shared
        if let saved = try await store.claimRead(key: key, request: request, recover: recover) { return saved }
        var slices: [BrowserRead.Slice] = []
        let outcome: Result<BrowserRead.Evidence, BrowserReadFailure>
        do {
            for (index, page) in request.pages.enumerated() {
                let next = index + 1 < request.pages.count ? request.origin + request.pages[index + 1].path : ""
                let slice: BrowserRead.Slice = try await withWorkflow(tabId: readTabID(session: page.session)) { tab, url, origin in
                    let expected = request.origin + page.path
                    guard tab.profile == request.profile, origin == request.origin, url.absoluteString == expected else {
                        throw BrowserReadFailure.scope
                    }
                    let value: Any?
                    do {
                        value = try await tab.webView.callAsyncJavaScript(BrowserRead.tableSumScript, arguments: [
                            "expected": expected, "next": next, "names": [request.columns.id, request.columns.filter, request.columns.amount],
                            "wanted": request.equals,
                        ], in: nil, contentWorld: .world(name: "VaporBrowserTableRead"))
                    } catch { throw BrowserReadFailure.contract }
                    guard tab.webView.url == url, !tab.webView.isLoading, !tab.workflowCancelled else { throw BrowserReadFailure.scope }
                    guard let value = value as? String, value.utf8.count <= 16_384,
                          let slice = try? JSONDecoder().decode(BrowserRead.Slice.self, from: Data(value.utf8)) else {
                        throw BrowserReadFailure.contract
                    }
                    return slice
                }
                slices.append(slice)
            }
            outcome = .success(try request.evidence(slices))
        } catch {
            outcome = .failure(error as? BrowserReadFailure ?? .scope)
        }
        return try await store.finishRead(key: key, request: request, outcome: outcome)
    }
}
