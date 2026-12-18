const origin = "https://news.ycombinator.com";
const tabs = ["about", "submitted", "comments"];
const clean = s => typeof s === "string" ? s.replace(/\s+/g, " ").trim() : "";
const multiline = s => typeof s === "string" ? s.trim() : "";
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
// The sandbox has no clock or Date, so convert Unix seconds to a UTC timestamp by hand.
const isoFromSeconds = seconds => {
  const days = Math.floor(seconds / 86400);
  const rest = seconds - days * 86400;
  const z = days + 719468;
  const era = Math.floor(z / 146097);
  const doe = z - era * 146097;
  const yoe = Math.floor((doe - Math.floor(doe / 1460) + Math.floor(doe / 36524) - Math.floor(doe / 146096)) / 365);
  const doy = doe - (365 * yoe + Math.floor(yoe / 4) - Math.floor(yoe / 100));
  const mp = Math.floor((5 * doy + 2) / 153);
  const day = doy - Math.floor((153 * mp + 2) / 5) + 1;
  const month = mp < 10 ? mp + 3 : mp - 9;
  const year = yoe + era * 400 + (month <= 2 ? 1 : 0);
  const pad = (n, w = 2) => String(n).padStart(w, "0");
  return pad(year, 4) + "-" + pad(month) + "-" + pad(day) + "T" + pad(Math.floor(rest / 3600)) + ":" +
    pad(Math.floor(rest % 3600 / 60)) + ":" + pad(rest % 60) + "Z";
};
const itemId = href => clean(href).match(/^item\?id=(\d{1,12})(?:#\d+)?$/)?.[1] ?? null;
const destination = (href, id) => {
  const value = clean(href);
  if (value === "item?id=" + id) return origin + "/item?id=" + id;
  return /^https?:\/\/[^\s/?#]+[^\s]*$/i.test(value) && value.length <= 2048 ? value : null;
};

function readStory(raw, handle) {
  const id = clean(raw?.id);
  const title = clean(raw?.title);
  if (!/^\d{1,12}$/.test(id) || !title) return null;
  const link = destination(raw.href, id);
  const author = clean(raw.author);
  if (!link || (author && author.toLowerCase() !== handle.toLowerCase())) return null;
  const comments = clean(raw.comments);
  return {
    id, url: origin + "/item?id=" + id, link, title, author: author || null, kind: author ? "story" : "job",
    domain: clean(raw.site) || null, createdAt: timestamp(raw.age),
    metrics: {
      points: count(raw.score, /^(-?\d+)\s+points?$/),
      comments: /^discuss$/i.test(comments) ? 0 : count(comments, /^(\d+)\s+comments?$/)
    }
  };
}

// Only top-level rows on the comments page belong to the user. Nested rows carry an ID and depth only.
function readComment(raw) {
  const id = clean(raw?.id);
  if (/^\d{1,12}$/.test(id) && /^[1-9]\d{0,2}$/.test(clean(raw?.indent))) return { id, nested: true };
  const marker = clean(raw?.marker).match(/^\[(deleted|flagged|dead)\]/i)?.[1]?.toLowerCase() ?? null;
  const text = multiline(raw?.text);
  const parentId = itemId(raw?.parent);
  const storyId = itemId(raw?.story);
  if (!/^\d{1,12}$/.test(id) || clean(raw?.indent) !== "0" || (!text && !marker) ||
      (text && !clean(raw.author)) || !parentId || !storyId) return null;
  return {
    id, url: origin + "/item?id=" + id, author: clean(raw.author) || null, text: text || null, status: text ? "visible" : marker,
    createdAt: timestamp(raw.age), parentId, storyId, storyTitle: clean(raw.storyTitle) || null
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
  const handle = clean(params.handle);
  const { tab = "about", cursor, maxItems = 30 } = params;
  if (!/^[\w-]{2,15}$/.test(handle)) return failure("Enter a Hacker News username.");
  if (!tabs.includes(tab)) return failure("Choose about, submitted, or comments.");
  if (cursor !== undefined && (tab === "about" || !/^\d{1,12}$/.test(clean(String(cursor))))) {
    return failure("Use the nextCursor from an earlier submitted or comments read.");
  }
  if (mode !== "project_dom" || page?.origin !== origin) return failure("Open the requested Hacker News profile.");
  if (page.blocked === true) return failure("Hacker News is limiting requests. Wait a minute, then try again.");
  if (page.notFound === true) return failure("Hacker News has no user with that name.");
  const search = query(page.search);
  if (page.pathname !== "/user" || !search || Object.keys(search).join() !== "id" ||
      search.id.toLowerCase() !== handle.toLowerCase() || page.op !== "user") {
    return failure("Open the requested Hacker News profile.");
  }
  const fields = page.fields;
  const user = clean(fields?.user);
  const karma = count(fields?.karma, /^(-?\d+)$/);
  const seconds = /^\d{1,12}$/.test(clean(fields?.timestamp)) ? Number(fields.timestamp) : NaN;
  if (!user || karma === null || !Number.isFinite(seconds)) return failure("The Hacker News profile is missing its name, karma, or creation date.");
  if (user.toLowerCase() !== handle.toLowerCase()) return failure("The Hacker News page shows a different user.");
  const profile = {
    handle: user, url: origin + "/user?id=" + user, createdAt: isoFromSeconds(seconds),
    karma, about: multiline(fields.about) || null
  };
  if (tab === "about") return { ok: true, inspectedCount: 1, output: { tab, profile } };

  const list = page.list;
  const path = (tab === "submitted" ? "/submitted" : "/threads") + "?id=" + user + (cursor === undefined ? "" : "&next=" + cursor);
  if (!list || list.path !== path) return failure("Open the requested Hacker News profile list.");
  if (list.status === 429 || list.status === 503) return failure("Hacker News is limiting requests. Wait a minute, then try again.");
  if (list.status !== 200 || list.op !== (tab === "submitted" ? "submitted" : "threads")) {
    return failure("Open the requested Hacker News profile list.");
  }
  if (list.listed !== true || !Array.isArray(list.rows)) return failure("Wait for Hacker News to load the list.");
  const seen = new Set();
  const items = [];
  let dropped = false;
  for (const raw of list.rows) {
    const item = tab === "submitted" ? readStory(raw, user) : readComment(raw);
    if (!item) return failure("A Hacker News row is missing its ID, author, text, or link.");
    if (item.nested) continue;
    if (tab === "comments" && item.author && item.author.toLowerCase() !== user.toLowerCase()) {
      return failure("The Hacker News comments page shows a comment from a different user.");
    }
    if (seen.has(item.id)) continue;
    seen.add(item.id);
    if (items.length < Math.min(100, Math.max(1, maxItems))) items.push(item);
    else dropped = true;
  }
  const next = clean(list.more).match(/^(?:submitted|threads)\?id=([\w-]+)&next=(\d{1,12})(?:&n=\d{1,6})?$/);
  if (next && next[1].toLowerCase() !== user.toLowerCase()) return failure("The Hacker News list links to a different user.");
  return {
    ok: true, inspectedCount: 1 + list.rows.length,
    output: { tab, profile, cursor: cursor === undefined ? null : String(cursor), ...paged(items, dropped, clean(list.more), next ? next[2] : null) }
  };
}
