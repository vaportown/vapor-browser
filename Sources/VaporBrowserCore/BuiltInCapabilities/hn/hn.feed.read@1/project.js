const origin = "https://news.ycombinator.com";
const tabs = ["news", "newest", "best", "ask", "show", "jobs"];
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
const destination = (href, id) => {
  const value = clean(href);
  if (value === "item?id=" + id) return origin + "/item?id=" + id;
  return /^https?:\/\/[^\s/?#]+[^\s]*$/i.test(value) && value.length <= 2048 ? value : null;
};
const nextCursor = href => {
  const match = clean(href).match(/[?&](?:p|next)=(\d{1,12})(?:&|$)/);
  return match ? match[1] : null;
};

function readStory(raw) {
  const id = clean(raw?.id);
  const title = clean(raw?.title);
  if (!/^\d{1,12}$/.test(id) || !title) return null;
  const link = destination(raw.href, id);
  if (!link) return null;
  const author = clean(raw.author);
  const comments = clean(raw.comments);
  return {
    id, url: origin + "/item?id=" + id, link, title, author: author || null,
    kind: author ? "story" : "job", domain: clean(raw.site) || null, createdAt: timestamp(raw.age),
    rank: count(raw.rank, /^(\d+)\.?$/),
    metrics: {
      points: count(raw.score, /^(-?\d+)\s+points?$/),
      comments: /^discuss$/i.test(comments) ? 0 : count(comments, /^(\d+)\s+comments?$/)
    }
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
  const { tab = "news", cursor, maxItems = 30 } = params;
  if (!tabs.includes(tab)) return failure("Choose news, newest, best, ask, show, or jobs.");
  if (cursor !== undefined && !/^\d{1,12}$/.test(clean(String(cursor)))) {
    return failure("Use the nextCursor from an earlier Hacker News read.");
  }
  if (mode !== "project_dom" || page?.origin !== origin) return failure("Open the requested Hacker News list.");
  if (page.blocked === true) return failure("Hacker News is limiting requests. Wait a minute, then try again.");
  const search = query(page.search);
  const key = tab === "newest" || tab === "jobs" ? "next" : "p";
  const expected = cursor === undefined ? {} : { [key]: String(cursor) };
  const pathOk = page.pathname === "/" + tab || (tab === "news" && page.pathname === "/");
  if (!pathOk || !search || Object.keys(search).some(name => name !== "n" && search[name] !== expected[name]) ||
      Object.keys(expected).some(name => search[name] !== expected[name])) {
    return failure("Open the requested Hacker News list.");
  }
  if (page.op !== tab) return failure("The Hacker News page reports a different list than the one requested.");
  if (page.listed !== true || !Array.isArray(page.rows)) return failure("Wait for Hacker News to load the list.");
  const seen = new Set();
  const items = [];
  let dropped = false;
  for (const row of page.rows) {
    const story = readStory(row);
    if (!story) return failure("A Hacker News row is missing its ID, title, or link.");
    if (seen.has(story.id)) continue;
    seen.add(story.id);
    if (items.length < Math.min(100, Math.max(1, maxItems))) items.push(story);
    else dropped = true;
  }
  const next = nextCursor(page.more);
  return {
    ok: true, inspectedCount: page.rows.length,
    output: { tab, cursor: cursor === undefined ? null : String(cursor), ...paged(items, dropped, clean(page.more), next) }
  };
}
