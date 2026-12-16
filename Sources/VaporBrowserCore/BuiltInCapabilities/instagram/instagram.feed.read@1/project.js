const origin = "https://www.instagram.com";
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

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom" || page?.origin !== origin) return fail("Use the requested Instagram page.");
  if (!username(params.handle)) return fail("Enter an Instagram username without @.");
  const limit = params.maxItems ?? 12;
  if (!Number.isInteger(limit) || limit < 1 || limit > 25) return fail("Choose a maximum from 1 to 25 posts.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Instagram to finish loading.");
  const handle = params.handle.toLowerCase();
  const path = "/" + handle;
  const matches = value => clean(value).replace(/\/$/, "").toLowerCase() === path;
  const identity = verifiedProfile(page, handle);
  if (!samePage(page, matches) || !identity) return fail("Open the requested Instagram profile.");
  if (!Array.isArray(page.cards)) return fail("Wait for the Instagram grid to load.");
  const items = [];
  const seen = new Set();
  for (const card of page.cards) {
    const link = clean(card?.path).match(/^\/([\w.]+)\/(p|reel)\/([\w-]{1,32})\/?$/);
    if (!link || link[1].toLowerCase() !== handle) return fail("Check the Instagram post links on this profile.");
    const [, , segment, shortcode] = link;
    if (seen.has(shortcode)) continue;
    seen.add(shortcode);
    const altText = clean(card.alt);
    items.push({
      id: shortcode, shortcode, kind: segment === "p" ? "post" : "reel",
      url: origin + "/" + segment + "/" + shortcode + "/", author: handle,
      text: null, createdAt: null, metrics: null, media: altText ? { altText } : null
    });
    if (items.length === limit) break;
  }
  if (!items.length) return fail("Wait for the Instagram grid to load.");
  return {
    ok: true, inspectedCount: page.cards.length,
    output: { availability: "available", handle, count: items.length, items }
  };
}
