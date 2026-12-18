const origin = "https://hn.algolia.com";
const hnOrigin = "https://news.ycombinator.com";
const clean = s => typeof s === "string" ? s.replace(/\s+/g, " ").trim() : "";
const multiline = s => typeof s === "string" ? s.trim() : "";
const failure = reason => ({ ok: false, reason });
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
const timestamp = raw => /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/.test(clean(raw)) ? clean(raw).replace(/\.\d+Z$/, "Z") : null;
const external = value => /^https?:\/\/[^\s/?#]+[^\s]*$/i.test(clean(value)) && clean(value).length <= 2048 ? clean(value) : null;
const hnId = value => Number.isSafeInteger(value) && value > 0 ? String(value) : null;

function readHit(raw, kind) {
  const id = clean(raw?.objectID);
  if (!/^\d{1,12}$/.test(id) || !Array.isArray(raw.tags) || !raw.tags.includes(kind === "story" ? "story" : "comment")) return null;
  const author = clean(raw.author);
  const createdAt = timestamp(raw.createdAt);
  if (!author || !createdAt) return null;
  const url = hnOrigin + "/item?id=" + id;
  if (kind === "story") {
    const title = clean(raw.title);
    if (!title) return null;
    return {
      id, kind, url, link: external(raw.url) ?? url, title, author, createdAt, text: multiline(raw.storyText) || null,
      metrics: { points: Number.isSafeInteger(raw.points) ? raw.points : null, comments: Number.isSafeInteger(raw.numComments) ? raw.numComments : null }
    };
  }
  const text = multiline(raw.commentText);
  const storyId = hnId(raw.storyId);
  const parentId = hnId(raw.parentId);
  if (!text || !storyId || !parentId) return null;
  return {
    id, kind, url, author, createdAt, text, parentId, storyId, storyTitle: clean(raw.storyTitle) || null,
    storyLink: external(raw.storyUrl), metrics: { points: Number.isSafeInteger(raw.points) ? raw.points : null }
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
  const { tab = "stories", sort = "relevance", cursor = "0", maxItems = 20 } = params;
  const text = clean(params.query);
  if (!text || text.length > 512) return failure("Enter a search query of up to 512 characters.");
  if (!["stories", "comments"].includes(tab)) return failure("Choose stories or comments.");
  if (!["relevance", "date"].includes(sort)) return failure("Choose relevance or date.");
  if (!/^\d{1,3}$/.test(clean(String(cursor)))) return failure("Use the nextCursor from an earlier Hacker News search.");
  if (!Number.isInteger(maxItems) || maxItems < 1 || maxItems > 100) return failure("Set maxItems from 1 to 100.");
  const limit = maxItems;
  if (mode !== "project_dom" || page?.origin !== origin) return failure("Open the requested Hacker News search.");
  if (page.parsed !== true) return failure("Hacker News search did not return JSON.");
  if (Number.isInteger(page.status) && page.status === 429) return failure("Hacker News search is limiting requests. Wait a minute, then try again.");
  if (Number.isInteger(page.status) && page.status >= 400) return failure("Hacker News search refused the request.");
  const search = query(page.search);
  const kind = tab === "stories" ? "story" : "comment";
  const expected = { query: null, tags: kind, hitsPerPage: String(maxItems), page: String(cursor) };
  if (page.pathname !== (sort === "date" ? "/api/v1/search_by_date" : "/api/v1/search") || !search ||
      Object.keys(search).sort().join() !== "hitsPerPage,page,query,tags" ||
      Object.keys(expected).some(name => expected[name] !== null && search[name] !== expected[name])) {
    return failure("Open the requested Hacker News search.");
  }
  if (clean(page.query) !== text || page.page !== Number(cursor)) return failure("Hacker News search answered a different query.");
  if (!Array.isArray(page.hits)) return failure("Hacker News search returned no result list.");
  const seen = new Set();
  const items = [];
  let duplicates = 0;
  for (const raw of page.hits) {
    const item = readHit(raw, kind);
    if (!item) return failure("A Hacker News search result is missing its ID, type, author, date, or text.");
    if (seen.has(item.id)) { duplicates++; continue; }
    seen.add(item.id);
    if (items.length < limit) items.push(item);
  }
  const more = Number.isInteger(page.nbPages) && page.page + 1 < page.nbPages && page.hits.length > 0;
  return {
    ok: true, inspectedCount: page.hits.length,
    output: {
      query: text, tab, sort, cursor: String(cursor), totalHits: Number.isSafeInteger(page.nbHits) ? page.nbHits : null,
      ...paged(items, page.hits.length > items.length + duplicates, more, more ? String(page.page + 1) : null)
    }
  };
}
