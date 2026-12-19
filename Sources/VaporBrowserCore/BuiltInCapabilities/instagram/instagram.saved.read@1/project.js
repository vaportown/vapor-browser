const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
// Shared by saved and search: grid cards without authors.
function gridItems(cards, limit) {
  const items = [];
  const seen = new Set();
  for (const card of cards) {
    const link = clean(card?.path).match(/^\/(?:[\w.]+\/)?(p|reel)\/([\w-]{1,32})\/?$/);
    if (!link || (card.alt !== undefined && typeof card.alt !== "string")) return null;
    const [, segment, shortcode] = link;
    if (seen.has(shortcode)) continue;
    seen.add(shortcode);
    const altText = clean(card.alt);
    items.push({
      id: shortcode, shortcode, kind: segment === "reel" || card.reel === true ? "reel" : "post",
      url: origin + "/" + segment + "/" + shortcode + "/", author: null,
      text: null, createdAt: null, metrics: null, media: altText ? { altText } : null
    });
    if (items.length === limit) break;
  }
  return items;
}

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom" || page?.origin !== origin) return fail("Use the requested Instagram page.");
  if (!username(params.handle)) return fail("Enter your Instagram username without @.");
  const limit = params.maxItems ?? 12;
  if (!Number.isInteger(limit) || limit < 1 || limit > 25) return fail("Choose a maximum from 1 to 25 posts.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Instagram to finish loading.");
  const handle = params.handle.toLowerCase();
  const path = "/" + handle + "/saved/all-posts/";
  const matches = value => clean(value).toLowerCase() === path;
  // Instagram sends anyone else's saved page to their profile, so the path and back link prove the owner.
  if (!matches(page.pathname) || !Array.isArray(page.references) || !page.references.every(matches) ||
      !Array.isArray(page.backLinks) || !page.backLinks.some(link => clean(link).toLowerCase() === "/" + handle + "/saved/")) {
    return fail("Open your own Instagram saved posts. Use your own username as handle.");
  }
  if (!Array.isArray(page.cards)) return fail("Wait for your saved posts to load.");
  if (!page.cards.length) {
    if (page.empty === true) return { ok: true, inspectedCount: 0, output: { availability: "available", handle, count: 0, items: [] } };
    return fail("Wait for your saved posts to load.");
  }
  const items = gridItems(page.cards, limit);
  if (!items) return fail("Check the Instagram saved post links.");
  return {
    ok: true, inspectedCount: page.cards.length,
    output: { availability: "available", handle, count: items.length, items }
  };
}
