// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

extension BrowserRead {
    // Fixed source in an isolated main-frame world. Inputs enter through WebKit's argument bridge.
    // Read bounded text nodes only. No calls into page scripts, network, controls, or storage.
    public static let tableSumScript = """
    if (location.href !== expected || document.readyState === "loading") return null;
    // Count every node, including non-text descendants, before using any live table collection.
    const tree = document.createTreeWalker(document, NodeFilter.SHOW_ALL);
    const tables = [];
    let count = 0, nextLink = null;
    for (let node = tree.nextNode(); node; node = tree.nextNode()) {
        if (++count > 16000) return null;
        if (node instanceof HTMLTableElement) {
            if (tables.length === 16) return null;
            tables.push(node);
        }
        if (node instanceof HTMLBaseElement && (node.getAttribute("href") || "").length > 512) return null;
        if (!(node instanceof HTMLAnchorElement || node instanceof HTMLLinkElement)) continue;
        const rel = node.getAttribute("rel") || "";
        if (rel.length > 128) return null;
        if (!rel.toLowerCase().split(/[\\t\\n\\f\\r ]+/).includes("next")) continue;
        const href = node.getAttribute("href");
        if (nextLink || href === null || href.length > 512) return null;
        nextLink = node;
    }
    if (Boolean(nextLink) !== Boolean(next) || (nextLink && nextLink.href !== next)) return null;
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
