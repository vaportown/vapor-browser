const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const path = "/notifications/";

// The page shows no ids or exact times. Kind comes from the sentence Instagram writes.
function kindOf(text) {
  if (/\bstarted following you\b/i.test(text)) return "follow";
  if (/\brequested to follow you\b/i.test(text)) return "follow_request";
  if (/\bmentioned you\b/i.test(text)) return "mention";
  if (/\b(?:commented|replied)\b/i.test(text)) return "comment";
  if (/\bliked your (?:comment|reply)\b/i.test(text)) return "comment_like";
  if (/\bliked your\b/i.test(text)) return "like";
  if (/\btagged you\b/i.test(text)) return "tag";
  return "other";
}

function target(paths) {
  for (const value of paths) {
    const post = clean(value).match(/^\/(?:[\w.]+\/)?(p|reel)\/([\w-]{1,32})\//);
    if (post) return { kind: post[1] === "p" ? "post" : "reel", shortcode: post[2], url: origin + "/" + post[1] + "/" + post[2] + "/" };
    if (/^\/stories\//.test(clean(value))) return { kind: "story", shortcode: null, url: null };
  }
  return null;
}

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom" || page?.origin !== origin) return fail("Use the requested Instagram page.");
  const limit = params.maxItems ?? 20;
  if (!Number.isInteger(limit) || limit < 1 || limit > 50) return fail("Choose a maximum from 1 to 50 notifications.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Instagram to finish loading.");
  const matches = value => clean(value) === path;
  if (!matches(page.pathname) || !Array.isArray(page.references) || !page.references.every(matches)) {
    return fail("Open the Instagram notifications page.");
  }
  if (!Array.isArray(page.rows)) return fail("Wait for Instagram to load notifications.");
  if (!page.rows.length) {
    if (page.empty === true) return { ok: true, inspectedCount: 0, output: { availability: "available", count: 0, items: [] } };
    return fail("Wait for Instagram to load notifications.");
  }
  const items = [];
  for (const row of page.rows) {
    const text = clean(row?.text);
    if (!text || text.length > 600 || !Array.isArray(row.actors) || !Array.isArray(row.targets)) {
      return fail("Check the Instagram notification format.");
    }
    const actors = [];
    for (const link of row.actors) {
      const handle = clean(link).match(/^\/([\w.]{1,30})\/?$/)?.[1];
      if (!username(handle)) return fail("Check the Instagram notification format.");
      if (!actors.includes(handle.toLowerCase())) actors.push(handle.toLowerCase());
    }
    items.push({
      kind: kindOf(text), text, actors, section: clean(row.section) || null,
      timeLabel: clean(row.timeLabel) || null, target: target(row.targets)
    });
    if (items.length === limit) break;
  }
  return {
    ok: true, inspectedCount: page.rows.length,
    output: { availability: "available", count: items.length, hasMore: page.rows.length > items.length ? true : null, items }
  };
}
