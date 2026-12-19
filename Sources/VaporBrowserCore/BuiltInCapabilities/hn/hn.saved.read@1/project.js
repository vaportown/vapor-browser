const origin = "https://news.ycombinator.com";
const clean = s => typeof s === "string" ? s.replace(/\s+/g, " ").trim() : "";
const multiline = s => typeof s === "string" ? s.trim() : "";
const failure = reason => ({ ok: false, reason });
const cursorPattern = /^(?:p=\d{1,6}|next=\d{1,12}(?:&n=\d{1,6})?(?:&time=[0-9.e+]{1,24})?)$/;
// HN prints UTC timestamps without a zone, sometimes followed by Unix seconds.
const timestamp = raw => {
  const match = clean(raw).match(/^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\s+\d+)?$/);
  return match ? match[1] + "Z" : null;
};
const itemId = href => clean(href).match(/^item\?id=(\d{1,12})(?:#\d+)?$/)?.[1] ?? null;
const same = (a, b) => typeof a === "string" && typeof b === "string" && a.toLowerCase() === b.toLowerCase();
const count = (raw, pattern) => {
  const match = clean(raw).replace(/,/g, "").match(pattern);
  const value = match ? Number(match[1]) : NaN;
  return Number.isSafeInteger(value) ? value : null;
};
const destination = (href, id) => {
  const value = clean(href);
  if (value === "item?id=" + id) return origin + "/item?id=" + id;
  return /^https?:\/\/[^\s/?#]+[^\s]*$/i.test(value) && value.length <= 2048 ? value : null;
};

function readStory(raw) {
  const id = clean(raw?.id);
  const title = clean(raw?.title);
  const link = destination(raw?.href, id);
  if (raw?.kind !== "story" || !/^\d{1,12}$/.test(id) || !title || !link) return null;
  const author = clean(raw.author);
  const comments = clean(raw.comments);
  return {
    id, type: "story", url: origin + "/item?id=" + id, link, title, author: author || null,
    domain: clean(raw.site) || null, createdAt: timestamp(raw.age),
    metrics: {
      points: count(raw.score, /^(-?\d+)\s+points?$/),
      comments: /^discuss$/i.test(comments) ? 0 : count(comments, /^(\d+)\s+comments?$/)
    }
  };
}

function readComment(raw) {
  const id = clean(raw?.id);
  const text = multiline(raw?.text);
  const marker = clean(raw?.marker).match(/^\[(deleted|flagged|dead)\]/i)?.[1]?.toLowerCase() ?? null;
  const author = clean(raw?.author);
  const storyId = itemId(raw?.story);
  if (raw?.kind !== "comment" || !/^\d{1,12}$/.test(id) || (!text && !marker) || (text && !author) || !storyId) return null;
  return {
    id, type: "comment", url: origin + "/item?id=" + id, author: author || null, text: text || null,
    status: text ? "visible" : marker, createdAt: timestamp(raw.age), parentId: itemId(raw.parent),
    storyId, storyTitle: clean(raw.storyTitle) || null
  };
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

// A cursor names the next HN page. If this read leaves out rows of the current page, that cursor would skip them,
// so report the cut instead. Raise maxItems to read the rest of the page.
function paged(items, dropped, more, next) {
  const list = bounded(items);
  const cut = dropped || list.truncated === true;
  return { ...list, nextCursor: cut ? null : next, hasMore: cut || Boolean(more), ...(cut ? { truncated: true } : {}) };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const { list = "favorites", kind = "stories", cursor, maxItems = 30 } = params;
  if (!["favorites", "upvoted"].includes(list) || !["stories", "comments"].includes(kind)) {
    return failure("Choose the favorites or upvoted list, and stories or comments.");
  }
  if (cursor !== undefined && !cursorPattern.test(String(cursor))) {
    return failure("Use the nextCursor from an earlier read of the same Hacker News list.");
  }
  if (mode !== "project_dom" || page?.origin !== origin) return failure("Open Hacker News in the signed-in profile.");
  if (page.blocked === true) return failure("Hacker News is limiting requests. Wait a minute, then try again.");
  if (page.pathname !== "/lists" || page.op !== "lists") return failure("Open Hacker News in the signed-in profile.");
  if (page.availability === "needs_sign_in") return { ok: true, inspectedCount: 0, output: { availability: "needs_sign_in" } };
  const viewer = clean(page.viewer);
  if (!/^[\w-]{2,15}$/.test(viewer) || page.observedViewerHandle !== page.viewer) {
    return failure("Open Hacker News in the signed-in profile.");
  }
  const path = "/" + list + "?id=" + viewer + (kind === "comments" ? "&comments=t" : "") + (cursor === undefined ? "" : "&" + cursor);
  if (page.listPath !== path) return failure("Open the requested list for the signed-in Hacker News account.");
  if (page.listStatus === 429 || page.listStatus === 503) return failure("Hacker News is limiting requests. Wait a minute, then try again.");
  if (page.listStatus !== 200 || page.listOp !== list) return failure("Open the requested list for the signed-in Hacker News account.");
  if (!same(page.listViewer, viewer)) return failure("The list belongs to a different Hacker News session.");
  if (page.listed !== true || !Array.isArray(page.rows)) return failure("Wait for Hacker News to load the list.");

  const read = kind === "comments" ? readComment : readStory;
  const limit = Math.min(100, Math.max(1, maxItems));
  const seen = new Set();
  const items = [];
  let dropped = false;
  for (const row of page.rows) {
    const item = read(row);
    if (!item) return failure("A Hacker News " + (kind === "comments" ? "comment" : "story") + " row is missing its ID, title, text, or link.");
    if (seen.has(item.id)) continue;
    seen.add(item.id);
    if (items.length < limit) items.push(item);
    else dropped = true;
  }
  const more = clean(page.more);
  const next = more.match(/^(favorites|upvoted)\?id=([\w-]+)(&comments=t)?&(.+)$/);
  if (more && (!next || next[1] !== list || !same(next[2], viewer) || Boolean(next[3]) !== (kind === "comments") ||
      !cursorPattern.test(next[4]))) {
    return failure("The list links to a different Hacker News page.");
  }
  return {
    ok: true, inspectedCount: page.rows.length,
    output: {
      availability: "available", list, kind, viewer, cursor: cursor === undefined ? null : String(cursor),
      ...paged(items, dropped, more, next ? next[4] : null)
    }
  };
}
