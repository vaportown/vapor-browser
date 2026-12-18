const origin = "https://news.ycombinator.com";
const clean = s => typeof s === "string" ? s.replace(/\s+/g, " ").trim() : "";
const multiline = s => typeof s === "string" ? s.trim() : "";
const failure = reason => ({ ok: false, reason });
// HN prints UTC timestamps without a zone, sometimes followed by Unix seconds.
const timestamp = raw => {
  const match = clean(raw).match(/^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\s+\d+)?$/);
  return match ? match[1] + "Z" : null;
};
const itemId = href => clean(href).match(/^item\?id=(\d{1,12})(?:#\d+)?$/)?.[1] ?? null;
const same = (a, b) => typeof a === "string" && typeof b === "string" && a.toLowerCase() === b.toLowerCase();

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

// A cursor names the next HN page. If this read leaves out rows of the current page, that cursor would skip them,
// so report the cut instead. Raise maxItems to read the rest of the page.
function paged(items, dropped, more, next) {
  const list = bounded(items);
  const cut = dropped || list.truncated === true;
  return { ...list, nextCursor: cut ? null : next, hasMore: cut || Boolean(more), ...(cut ? { truncated: true } : {}) };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const { cursor, maxItems = 25 } = params;
  if (cursor !== undefined && !/^\d{1,12}$/.test(clean(String(cursor)))) {
    return failure("Use the nextCursor from an earlier Hacker News replies read.");
  }
  if (mode !== "project_dom" || page?.origin !== origin) return failure("Open Hacker News in the signed-in profile.");
  if (page.blocked === true) return failure("Hacker News is limiting requests. Wait a minute, then try again.");
  if (page.pathname !== "/lists" || page.op !== "lists") return failure("Open Hacker News in the signed-in profile.");
  if (page.availability === "needs_sign_in") return { ok: true, inspectedCount: 0, output: { availability: "needs_sign_in" } };
  const viewer = clean(page.viewer);
  if (!/^[\w-]{2,15}$/.test(viewer) || page.observedViewerHandle !== page.viewer) {
    return failure("Open Hacker News in the signed-in profile.");
  }
  const list = page.list;
  const path = "/threads?id=" + viewer + (cursor === undefined ? "" : "&next=" + cursor);
  if (!list || list.path !== path) return failure("Open the replies page for the signed-in Hacker News account.");
  if (list.status === 429 || list.status === 503) return failure("Hacker News is limiting requests. Wait a minute, then try again.");
  if (list.status !== 200 || list.op !== "threads") return failure("Open the replies page for the signed-in Hacker News account.");
  if (!same(list.viewer, viewer)) return failure("The replies page belongs to a different Hacker News session.");
  if (list.listed !== true || !Array.isArray(list.rows)) return failure("Wait for Hacker News to load replies.");

  const ancestors = [];
  const seen = new Set();
  const replies = [];
  let story = null;
  for (const raw of list.rows) {
    const id = clean(raw?.id);
    const depth = /^\d{1,3}$/.test(clean(raw?.indent)) ? Number(raw.indent) : NaN;
    if (!/^\d{1,12}$/.test(id) || !Number.isInteger(depth)) return failure("A Hacker News reply is missing its ID, depth, author, or text.");
    const author = clean(raw.author) || null;
    if (depth === 0) {
      const storyId = itemId(raw.story);
      // Deleted comments lose their author. Every other top-level row must belong to the viewer.
      if (!storyId || (author && !same(author, viewer))) return failure("The replies page lists a comment from a different account.");
      story = { storyId, storyTitle: clean(raw.storyTitle) || null };
      ancestors.length = 0;
      ancestors[0] = { id, author };
      continue;
    }
    const marker = clean(raw.marker).match(/^\[(deleted|flagged|dead)\]/i)?.[1]?.toLowerCase() ?? null;
    const text = multiline(raw.text);
    if ((!text && !marker) || (text && !author) || !story) return failure("A Hacker News reply is missing its ID, depth, author, or text.");
    ancestors.length = depth;
    const parent = ancestors[depth - 1] ?? null;
    ancestors[depth] = { id, author };
    // A reply notifies the person only when it answers one of their comments.
    if (!parent || !same(parent.author, viewer) || same(author, viewer) || seen.has(id)) continue;
    seen.add(id);
    replies.push({
      id, type: "reply", url: origin + "/item?id=" + id, author, text: text || null, status: text ? "visible" : marker,
      createdAt: timestamp(raw.age), parentId: parent.id, ...story
    });
  }
  // Newest first. Timestamps share one fixed-width UTC format, and missing ones sort last.
  replies.sort((a, b) => (a.createdAt ?? "") < (b.createdAt ?? "") ? 1 : (a.createdAt ?? "") > (b.createdAt ?? "") ? -1 : 0);
  const limit = Math.min(100, Math.max(1, maxItems));
  const next = clean(list.more).match(/^threads\?id=([\w-]+)&next=(\d{1,12})(?:&n=\d{1,6})?$/);
  if (next && !same(next[1], viewer)) return failure("The replies page links to a different account.");
  return {
    ok: true, inspectedCount: list.rows.length,
    output: {
      availability: "available", viewer, cursor: cursor === undefined ? null : String(cursor),
      ...paged(replies.slice(0, limit), replies.length > limit, clean(list.more), next ? next[2] : null)
    }
  };
}
