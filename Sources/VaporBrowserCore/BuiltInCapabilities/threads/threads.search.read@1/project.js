const origin = "https://www.threads.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const stamp = value => typeof value === "string" &&
  /^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])T(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-]\d\d:?\d\d)$/.test(value);
const TABS = { top: ["", "Top"], recent: ["recent", "Recent"], profiles: ["profiles", "Profiles"] };

function post(row) {
  const path = clean(row?.path).match(/^\/@([\w.]+)\/post\/([\w-]{1,32})\/?$/);
  if (!path || !username(row.author) || path[1].toLowerCase() !== row.author.toLowerCase() ||
      !stamp(row.createdAt) || (!clean(row.text) && !clean(row.alt))) return null;
  const author = path[1].toLowerCase();
  const shortcode = path[2];
  return {
    kind: "post", id: shortcode, shortcode, url: origin + "/@" + author + "/post/" + shortcode, author,
    text: clean(row.text) || null, createdAt: row.createdAt, metrics: null,
    media: clean(row.alt) ? { altText: clean(row.alt) } : null
  };
}

function profile(row) {
  const paths = Array.isArray(row?.paths) ? row.paths : null;
  if (!paths || paths.length !== 1) return null;
  const handle = clean(paths[0]).match(/^\/@([\w.]{1,30})$/)?.[1];
  if (!username(handle)) return null;
  const button = row.button ?? null;
  if (button !== null && !["Follow", "Following", "Follow back", "Requested"].includes(button)) return null;
  const name = clean(row.name);
  return {
    kind: "profile", handle, displayName: name && name.toLowerCase() !== handle ? name : null,
    url: origin + "/@" + handle, followersText: clean(row.followers) || null,
    viewerFollowing: button === null ? null : button === "Following"
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom" || page?.origin !== origin) return fail("Use the requested Threads page.");
  const query = clean(params.query);
  if (!query || query.length > 100) return fail("Enter search text from 1 to 100 characters.");
  const tab = typeof params.tab === "string" ? params.tab.trim().toLowerCase() : "top";
  if (!TABS[tab]) return fail("Choose the top, recent, or profiles tab.");
  const limit = params.maxItems ?? 10;
  if (!Number.isInteger(limit) || limit < 1 || limit > 25) return fail("Choose a maximum from 1 to 25 results.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Threads to finish loading.");
  // The page, its query, its tab, and the visible search box must all name the requested search.
  const refs = Array.isArray(page.references) ? page.references : null;
  const [filter, label] = TABS[tab];
  const tabs = Array.isArray(page.selectedTabs) ? page.selectedTabs : null;
  if (page.pathname !== "/search" || !refs || !refs.every(path => path === "/search") || clean(page.query) !== query ||
      clean(page.filter) !== filter || !tabs || tabs.length !== 1 || tabs[0] !== label ||
      (clean(page.input) && clean(page.input) !== query)) {
    return fail("Open the requested Threads search.");
  }
  if (!Array.isArray(page.posts) || !Array.isArray(page.profiles)) return fail("Check the Threads search results format.");
  const items = [];
  const seen = new Set();
  const rows = tab === "profiles" ? page.profiles : page.posts;
  for (const row of rows) {
    const item = tab === "profiles" ? profile(row) : post(row);
    if (!item) return fail("Check the Threads search results format.");
    const key = item.kind === "post" ? item.id : item.handle;
    if (seen.has(key)) continue;
    seen.add(key);
    items.push(item);
    if (items.length === limit) break;
  }
  if (!items.length && page.empty !== true) return fail("Wait for Threads to show search results.");
  return {
    ok: true, inspectedCount: page.posts.length + page.profiles.length,
    output: { availability: "available", query, tab, count: items.length, items }
  };
}
