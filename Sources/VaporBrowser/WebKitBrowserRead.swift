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
                        value = try await tab.webView.callAsyncJavaScript(Self.tableSum, arguments: [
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

    // Fixed source in an isolated main-frame world. Inputs enter through WebKit's argument bridge.
    // Read bounded text nodes only. No calls into page scripts, network, controls, or storage.
    private static let tableSum = """
    if (location.href !== expected || document.readyState === "loading") return null;
    const links = document.querySelectorAll('a[rel~="next"], link[rel~="next"]');
    if (links.length !== (next ? 1 : 0) || (next && links[0].href !== next)) return null;
    function textOf(cell) {
        const walk = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT);
        let value = "", n = 0;
        for (let node = walk.nextNode(); node; node = walk.nextNode()) {
            if (++n > 32 || node.length + value.length > 128) throw Error("cell");
            value += node.data;
        }
        return value.trim();
    }
    let chosen, indices;
    const tables = document.getElementsByTagName("table");
    if (tables.length > 16) return null;
    for (const table of tables) {
        const head = table.tHead;
        if (!head || head.rows.length !== 1 || head.rows[0].cells.length > 32) continue;
        const labels = Array.from(head.rows[0].cells, textOf);
        const ix = names.map(n => labels.indexOf(n));
        if (ix.includes(-1)) continue;
        if (Array.from(head.rows[0].cells).some(c => c.tagName !== "TH" || c.colSpan !== 1 || c.rowSpan !== 1)) return null;
        if (chosen || names.some(n => labels.indexOf(n) !== labels.lastIndexOf(n))) return null;
        chosen = table; indices = ix;
    }
    if (!chosen || chosen.tBodies.length !== 1) return null;
    const rows = chosen.tBodies[0].rows, matches = [];
    if (rows.length > 500) return null;
    for (const row of rows) {
        if (row.cells.length !== chosen.tHead.rows[0].cells.length ||
            Array.from(row.cells).some(c => c.colSpan !== 1 || c.rowSpan !== 1)) return null;
        if (textOf(row.cells[indices[1]]) !== wanted) continue;
        const id = textOf(row.cells[indices[0]]), amount = textOf(row.cells[indices[2]]);
        if (!/^[A-Za-z0-9._-]{1,64}$/.test(id) || !/^(0|[1-9][0-9]{0,9})$/.test(amount) ||
            Number(amount) > 1000000000 || matches.length >= 100) return null;
        matches.push({id, amount: Number(amount)});
    }
    return JSON.stringify({rows: rows.length, matches});
    """
}
