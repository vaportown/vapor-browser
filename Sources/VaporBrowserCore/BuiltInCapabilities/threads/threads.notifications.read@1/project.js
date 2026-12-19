const origin = "https://www.threads.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const stamp = value => typeof value === "string" &&
  /^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])T(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-]\d\d:?\d\d)$/.test(value);
const route = value => clean(value).match(/^\/@([\w.]{1,30})\/post\/([\w-]{1,32})\/?$/);
const note = "Read from the visible Activity list. kind is follow, reply, or activity (likes, reposts, quotes, and mentions are not told apart there).";

function item(row) {
  if (!row || typeof row !== "object" || !Array.isArray(row.actors) || row.actors.length !== 1 || !Array.isArray(row.posts) ||
      !Array.isArray(row.notes) || !stamp(row.createdAt) || !Number.isSafeInteger(row.others) || row.others < 0) return null;
  const actor = clean(row.actors[0]).match(/^\/@([\w.]{1,30})$/)?.[1];
  if (!username(actor)) return null;
  const posts = [];
  for (const post of row.posts) {
    const match = route(post?.path);
    if (!match) return null;
    const entry = { author: match[1].toLowerCase(), shortcode: match[2], text: clean(post.text) };
    // A media link repeats the permalink without text. Keep one entry for each post.
    const prior = posts.find(other => other.author === entry.author && other.shortcode === entry.shortcode);
    if (!prior) posts.push(entry);
    else if (!prior.text) prior.text = entry.text;
  }
  const own = posts.find(post => post.author === actor);
  const subject = posts.find(post => post.author !== actor);
  const notes = row.notes.map(clean).filter(Boolean);
  const button = row.button ?? null;
  if (button !== null && !["Follow", "Following", "Follow back", "Requested"].includes(button)) return null;
  const kind = button !== null || notes.some(text => /^Followed\b/.test(text)) ? "follow" : own && row.actions === true ? "reply" : "activity";
  const url = post => post ? origin + "/@" + post.author + "/post/" + post.shortcode : null;
  return {
    kind, actor, othersCount: row.others, createdAt: row.createdAt,
    postUrl: url(own), subjectUrl: url(subject),
    text: (kind === "reply" ? own.text : notes.join(" ") || subject?.text || own?.text || "").slice(0, 500) || null,
    viewerFollowing: button === null ? null : button === "Following"
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom" || page?.origin !== origin) return fail("Use the requested Threads page.");
  const limit = params.maxItems ?? 20;
  if (!Number.isInteger(limit) || limit < 1 || limit > 50) return fail("Choose a maximum from 1 to 50 items.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Threads to finish loading.");
  const same = path => clean(path).replace(/\/$/, "") === "/activity";
  if (!same(page.pathname) || !Array.isArray(page.references) || !page.references.every(same)) return fail("Open the Threads Activity page.");
  if (!Array.isArray(page.rows)) return fail("Check the Threads activity format.");
  const items = [];
  for (const row of page.rows) {
    const entry = item(row);
    if (!entry) return fail("Check the Threads activity format.");
    if (items.length < limit) items.push(entry);
  }
  if (!items.length && page.empty !== true) return fail("Wait for Threads to show activity.");
  return {
    ok: true, inspectedCount: page.rows.length,
    output: { availability: "available", note, count: items.length, hasMore: page.rows.length > items.length ? true : null, items }
  };
}
