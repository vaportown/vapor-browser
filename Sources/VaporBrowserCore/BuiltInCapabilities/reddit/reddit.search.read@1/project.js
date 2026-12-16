const origin = "https://www.reddit.com";
const clean = value => typeof value === "string" ? value.trim() : "";
const failure = reason => ({ ok: false, reason });

function count(raw) {
  const parsed = clean(raw).replaceAll(",", "").match(/^(-?\d+(?:\.\d+)?)([km]?)$/i);
  if (!parsed) return null;
  const value = Math.round(Number(parsed[1]) * ({ k: 1000, m: 1000000 }[parsed[2].toLowerCase()] || 1));
  return Number.isSafeInteger(value) ? value : null;
}

function project(row, tab) {
  const path = clean(row?.permalink).split(/[?#]/)[0];
  const title = clean(row?.title);
  if (tab === "posts") {
    const post = path.match(/^\/r\/([\w-]+)\/comments\/([a-z0-9]+)(?:\/[\w-]*)?\/?$/i);
    if (!post || !title) return null;
    return {
      id: "t3_" + post[2], postId: post[2], title, subreddit: post[1], url: origin + path,
      author: null, text: null, createdAt: null, media: null,
      metrics: { score: count(row.score), comments: count(row.comments) }
    };
  }
  if (tab === "communities") {
    const community = path.match(/^\/r\/(\w{2,32})\/?$/i);
    if (!community) return null;
    return { name: community[1], title, description: clean(row.description), url: origin + "/r/" + community[1] + "/" };
  }
  const person = path.match(/^\/user\/([\w-]{2,40})\/?$/i);
  if (!person) return null;
  return { handle: person[1], displayName: title, url: origin + "/user/" + person[1] + "/" };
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
  const { query, tab = "posts", sort = "relevance", maxItems = 20 } = params;
  if (!clean(query) || !["communities", "people", "posts"].includes(tab) ||
      !["relevance", "hot", "top", "new", "comments"].includes(sort) ||
      (tab !== "posts" && sort !== "relevance")) {
    return failure("Enter a search query and use the sort option only for posts.");
  }
  if (mode !== "project_dom" || page?.origin !== origin || page.signedOut !== false ||
      !/^\/search\/?$/.test(page.pathname) || page.query !== query || page.tab !== tab || page.sort !== sort) {
    return failure("Open the requested Reddit search with the same query, category, and sort order.");
  }
  if (!Array.isArray(page.items) || (page.items.length === 0 && page.empty !== true)) {
    return failure("Wait for Reddit to load search results.");
  }
  const seen = new Set();
  const items = [];
  for (const row of page.items) {
    const result = project(row, tab);
    if (!result) continue;
    const key = result.id || result.url.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    items.push(result);
    if (items.length >= Math.min(100, Math.max(1, maxItems))) break;
  }
  if (page.items.length && !items.length) return failure("Reddit returned no matching search results.");
  return { ok: true, inspectedCount: page.items.length, output: { query, tab, sort, ...bounded(items) } };
}
