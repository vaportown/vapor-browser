const origin = "https://www.threads.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const samePage = (page, matches) => matches(page.pathname) && Array.isArray(page.references) &&
  page.references.length > 0 && page.references.every(matches);

function verifiedProfile(page, handle) {
  const title = clean(page.title).match(/^(.*?)\s*\(@([\w.]+)\)/);
  if (page.type !== "profile" || !title || title[2].toLowerCase() !== handle || !Array.isArray(page.names)) return null;
  const displayName = clean(title[1]);
  const matches = page.names.some(name => clean(name).replace(/^@/, "").toLowerCase() === handle ||
    (displayName && clean(name) === displayName));
  return matches ? { displayName: displayName || null } : null;
}

const stamp = value => typeof value === "string" &&
  /^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])T(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-]\d\d:?\d\d)$/.test(value);

function project(row) {
  const path = clean(row?.path).match(/^\/@([\w.]+)\/post\/([\w-]{1,32})\/?$/);
  if (!path || !username(row.author) || path[1].toLowerCase() !== row.author.toLowerCase() ||
      !stamp(row.createdAt) || (!clean(row.text) && !clean(row.alt))) return null;
  const author = path[1].toLowerCase();
  const shortcode = path[2];
  return {
    id: shortcode, shortcode, url: origin + "/@" + author + "/post/" + shortcode, author,
    text: clean(row.text) || null, createdAt: row.createdAt, metrics: null,
    media: clean(row.alt) ? { altText: clean(row.alt) } : null
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom" || page?.origin !== origin) return fail("Use the requested Threads page.");
  if (params.handle !== undefined && !username(params.handle)) return fail("Enter a Threads username without @.");
  const limit = params.maxItems ?? 12;
  if (!Number.isInteger(limit) || limit < 1 || limit > 25) return fail("Choose a maximum from 1 to 25 posts.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Threads to finish loading.");
  const handle = params.handle?.toLowerCase() || null;
  const matches = path => handle ? clean(path).toLowerCase().replace(/\/$/, "") === "/@" + handle : path === "/";
  if (!samePage(page, matches) || !Array.isArray(page.posts) ||
      (handle && !verifiedProfile(page, handle))) {
    return fail("Open the requested Threads feed.");
  }
  const seen = new Set();
  const items = [];
  for (const row of page.posts) {
    const post = project(row);
    if (!post) return fail("Check the Threads post author and permalink.");
    if ((handle && post.author !== handle) || seen.has(post.id)) continue;
    seen.add(post.id);
    items.push(post);
    if (items.length === limit) break;
  }
  if (!items.length) return fail("Wait for Threads to show posts in this feed.");
  return {
    ok: true, inspectedCount: page.posts.length,
    output: { availability: "available", handle, count: items.length, items }
  };
}
