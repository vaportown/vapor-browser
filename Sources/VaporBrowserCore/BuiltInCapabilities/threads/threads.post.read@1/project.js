const origin = "https://www.threads.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const samePage = (page, matches) => matches(page.pathname) && Array.isArray(page.references) &&
  page.references.length > 0 && page.references.every(matches);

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
  if (!username(params.handle)) return fail("Enter a Threads username without @.");
  const { shortcode } = params;
  if (typeof shortcode !== "string" || !/^[\w-]{1,32}$/.test(shortcode)) return fail("Enter the shortcode from the Threads link.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Threads to finish loading.");
  const handle = params.handle.toLowerCase();
  const matches = path => {
    const target = clean(path).match(/^\/@([\w.]+)\/post\/([\w-]{1,32})\/?$/);
    return target && target[1].toLowerCase() === handle && target[2] === shortcode;
  };
  if (!samePage(page, matches) || !Array.isArray(page.posts)) return fail("Open the requested Threads post.");
  const rows = page.posts.filter(row => matches(row?.path));
  const post = rows.length === 1 ? project(rows[0]) : null;
  if (!post) return fail("Check the Threads post author and permalink.");
  return { ok: true, inspectedCount: page.posts.length, output: { availability: "available", post } };
}
