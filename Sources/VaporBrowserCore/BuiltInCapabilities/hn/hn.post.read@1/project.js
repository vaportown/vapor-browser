const origin = "https://news.ycombinator.com";
const clean = s => typeof s === "string" ? s.replace(/\s+/g, " ").trim() : "";
const failure = reason => ({ ok: false, reason });
const count = (raw, pattern) => {
  const match = clean(raw).replace(/,/g, "").match(pattern);
  const value = match ? Number(match[1]) : NaN;
  return Number.isSafeInteger(value) ? value : null;
};
const query = search => {
  const out = {};
  for (const part of clean(search).replace(/^\?/, "").split("&")) {
    if (!part) continue;
    const [key, value = ""] = part.split("=");
    if (key in out) return null;
    out[key] = value;
  }
  return out;
};
// HN prints UTC timestamps without a zone, sometimes followed by Unix seconds.
const timestamp = raw => {
  const match = clean(raw).match(/^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\s+\d+)?$/);
  return match ? match[1] + "Z" : null;
};
const itemId = href => clean(href).match(/^item\?id=(\d{1,12})(?:#\d+)?$/)?.[1] ?? null;
const destination = (href, id) => {
  const value = clean(href);
  if (value === "item?id=" + id) return origin + "/item?id=" + id;
  return /^https?:\/\/[^\s/?#]+[^\s]*$/i.test(value) && value.length <= 2048 ? value : null;
};
const multiline = s => typeof s === "string" ? s.trim() : "";

function readItem(raw, id) {
  if (clean(raw?.id) !== id) return null;
  const title = clean(raw.title);
  const author = clean(raw.author) || null;
  const base = { id, url: origin + "/item?id=" + id, author, createdAt: timestamp(raw.age), text: multiline(raw.text) || null };
  const marker = clean(raw.marker).match(/^\[(deleted|dead|flagged)\]$/i)?.[1]?.toLowerCase();
  if (!title && !base.text && marker) {
    return {
      ...base, kind: null, status: marker, title: null, link: null, domain: null,
      parentId: itemId(raw.parent), storyId: itemId(raw.story), metrics: { points: null, comments: null }
    };
  }
  if (title) {
    const link = destination(raw.href, id);
    if (!link) return null;
    const comments = clean(raw.comments);
    return {
      ...base, kind: author ? "story" : "job", status: "visible", title, link, domain: clean(raw.site) || null, parentId: null, storyId: id,
      metrics: {
        points: count(raw.score, /^(-?\d+)\s+points?$/),
        comments: /^discuss$/i.test(comments) ? 0 : count(comments, /^(\d+)\s+comments?$/)
      }
    };
  }
  const parentId = itemId(raw.parent);
  const storyId = itemId(raw.story);
  if (!author || !parentId || !storyId) return null;
  return { ...base, kind: "comment", status: "visible", title: null, link: null, domain: null, parentId, storyId, metrics: { points: null, comments: null } };
}

// Reserve space for the envelope and metadata. Each non-ASCII code unit uses at most three UTF-8 bytes.
function bounded(comments) {
  let room = 224 * 1024;
  for (const [commentCount, item] of comments.entries()) {
    const json = JSON.stringify(item);
    room -= json.length + 1;
    if (room >= 0) {
      for (const run of json.match(/[^\x00-\x7f]+/g) || []) room -= 2 * run.length;
    }
    if (room < 0) return { commentCount, comments: comments.slice(0, commentCount), truncated: true };
  }
  return { commentCount: comments.length, comments };
}

// A cursor names the next HN page. If this read leaves out rows of the current page, that cursor would skip them,
// so report the cut instead. Raise maxItems to read the rest of the page.
function paged(items, dropped, more, next) {
  const list = bounded(items);
  const cut = dropped || list.truncated === true;
  return { ...list, nextCursor: cut ? null : next, hasMore: cut || Boolean(more), ...(cut ? { truncated: true } : {}) };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const id = clean(String(params.id ?? ""));
  const { cursor, maxComments = 100 } = params;
  if (!/^\d{1,12}$/.test(id)) return failure("Enter the numeric Hacker News item ID.");
  if (cursor !== undefined && !/^\d{1,4}$/.test(clean(String(cursor)))) {
    return failure("Use the nextCursor from an earlier read of the same item.");
  }
  if (mode !== "project_dom" || page?.origin !== origin) return failure("Open the requested Hacker News item.");
  if (page.blocked === true) return failure("Hacker News is limiting requests. Wait a minute, then try again.");
  if (page.notFound === true) return failure("Hacker News has no item with that ID.");
  const search = query(page.search);
  const expected = cursor === undefined ? { id } : { id, p: String(cursor) };
  if (page.pathname !== "/item" || !search || Object.keys(search).length !== Object.keys(expected).length ||
      Object.keys(expected).some(name => search[name] !== expected[name]) || page.op !== "item") {
    return failure("Open the requested Hacker News item.");
  }
  const post = readItem(page.item, id);
  if (!post) return failure("The Hacker News page shows a different or unreadable item.");
  if (!Array.isArray(page.comments)) return failure("Wait for Hacker News to load the discussion.");
  const ancestors = [];
  const seen = new Set();
  const comments = [];
  const limit = Math.min(500, Math.max(1, maxComments));
  for (const raw of page.comments) {
    const commentId = clean(raw?.id);
    const depth = /^\d{1,3}$/.test(clean(raw?.indent)) ? Number(raw.indent) : NaN;
    const marker = clean(raw?.marker).match(/^\[(deleted|flagged|dead)\]/i)?.[1]?.toLowerCase() ?? null;
    const body = multiline(raw?.text);
    if (!/^\d{1,12}$/.test(commentId) || !Number.isInteger(depth) || (!body && !marker) || (body && !clean(raw.author))) {
      return failure("A Hacker News comment is missing its ID, depth, author, or text.");
    }
    ancestors.length = depth;
    // A continuation page can start below the top level; its first ancestors are on an earlier page.
    const parentId = depth === 0 ? id : ancestors[depth - 1] ?? null;
    ancestors[depth] = commentId;
    if (seen.has(commentId)) continue;
    seen.add(commentId);
    if (comments.length >= limit) continue;
    comments.push({
      id: commentId, parentId, depth, author: clean(raw.author) || null, text: body || null,
      status: body ? "visible" : marker, createdAt: timestamp(raw.age), url: origin + "/item?id=" + commentId
    });
  }
  const next = clean(page.more).match(/^item\?id=(\d{1,12})&p=(\d{1,4})(?:&n=\d{1,6})?$/);
  if (next && next[1] !== id) return failure("The Hacker News page links to a different item.");
  return {
    ok: true, inspectedCount: 1 + page.comments.length,
    output: {
      post, cursor: cursor === undefined ? null : String(cursor),
      ...paged(comments, comments.length < seen.size, clean(page.more), next ? next[2] : null)
    }
  };
}
