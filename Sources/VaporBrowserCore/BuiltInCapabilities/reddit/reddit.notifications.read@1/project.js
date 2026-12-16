const origin = "https://www.reddit.com";
const failure = reason => ({ ok: false, reason });

// Notification links can include tracking queries. Keep only the same-site destination.
function destination(href) {
  if (typeof href !== "string") return null;
  const path = (href.startsWith(origin + "/") ? href.slice(origin.length) : href).split(/[?#]/)[0];
  return /^\/(?:r|user|comments|message|notifications)\/[\w%/-]*$/.test(path) ? origin + path : null;
}

// Reserve space for the envelope and metadata. Each non-ASCII code unit uses at most three UTF-8 bytes.
function bounded(items) {
  let room = 224 * 1024;
  for (const [count, item] of items.entries()) {
    const json = JSON.stringify(item);
    room -= json.length + 1;
    if (room >= 0) {
      for (const run of json.match(/[^\x00-\x7f]+/g) || []) room -= 2 * run.length;
    }
    if (room < 0) return { count, items: items.slice(0, count), truncated: true };
  }
  return { count: items.length, items };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const { unreadOnly = false, maxItems = 25 } = params;
  if (mode !== "project_dom" || page?.origin !== origin || page.signedOut !== false ||
      !/^\/notifications\/?$/.test(page.pathname)) {
    return failure("Open Reddit notifications in the signed-in profile.");
  }
  if (!Array.isArray(page.items) || (page.items.length === 0 && page.empty !== true)) {
    return failure("Wait for Reddit to load notifications.");
  }
  const seen = new Set();
  const items = [];
  let unreadCount = 0;
  for (const row of page.items) {
    if (typeof row?.id !== "string" || !row.id || typeof row.isRead !== "boolean" ||
        typeof row.text !== "string" || !row.text || typeof row.type !== "string" || !row.type) {
      return failure("A Reddit notification is missing its ID, type, text, or read state.");
    }
    if (seen.has(row.id)) continue;
    seen.add(row.id);
    if (!row.isRead) unreadCount++;
    if ((unreadOnly && row.isRead) || items.length >= Math.min(100, Math.max(1, maxItems))) continue;
    items.push({ id: row.id, type: row.type, isRead: row.isRead, text: row.text, url: destination(row.href) });
  }
  return { ok: true, inspectedCount: page.items.length, output: { unreadOnly, unreadCount, ...bounded(items) } };
}
