const origin = "https://www.reddit.com";
const clean = value => typeof value === "string" ? value.trim() : "";
const failure = reason => ({ ok: false, reason });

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

export function transform({ mode, params = {}, payload } = {}) {
  const handle = clean(params.handle);
  if (!/^[\w-]{2,40}$/.test(handle)) return failure("Enter your Reddit username without u/.");
  const limit = Math.min(100, Math.max(1, params.maxItems ?? 25));
  const path = "/user/" + handle + "/saved.json?limit=" + limit + "&raw_json=1";
  if (mode === "build_fetch") {
    if (payload?.origin !== origin ||
        typeof payload.subject !== "string" || !/^@t2_[a-z0-9]{1,32}$/.test(payload.subject) ||
        typeof payload.handle !== "string" || payload.handle.toLowerCase() !== "@" + handle.toLowerCase()) {
      return failure("Use the Reddit profile signed in as u/" + handle + ".");
    }
    return { ok: true, method: "GET", path, headers: { accept: "application/json" } };
  }
  // This package only projects the single, fresh response to its own request.
  const row = mode === "project_network" && Array.isArray(payload) && payload.length === 1 ? payload[0] : null;
  const listing = row?.body?.data;
  if (row?.url !== origin + path || row.method !== "GET" || row.status !== 200 ||
      row.body?.kind !== "Listing" || !Array.isArray(listing?.children)) {
    return failure("Reddit did not return the requested saved items.");
  }
  const items = [];
  const seen = new Set();
  for (const child of listing.children) {
    const d = child?.data;
    const link = clean(d?.permalink).match(/^\/r\/([\w-]+)\/comments\/([a-z0-9]+)\/[\w-]+(?:\/([a-z0-9]+))?\/?$/i);
    const isComment = child?.kind === "t1";
    if (!link || (!isComment && child.kind !== "t3") || isComment !== Boolean(link[3]) ||
        clean(d.subreddit).toLowerCase() !== link[1].toLowerCase() || d.saved !== true ||
        d.name !== child.kind + "_" + (link[3] || link[2])) {
      return failure("A Reddit saved item has a missing or inconsistent identifier.");
    }
    if (seen.has(d.name)) continue;
    seen.add(d.name);
    items.push({
      id: d.name, kind: isComment ? "comment" : "post", url: origin + d.permalink,
      subreddit: d.subreddit, author: clean(d.author), title: clean(isComment ? d.link_title : d.title),
      text: clean(isComment ? d.body : d.selftext).slice(0, 1000),
      score: Number.isSafeInteger(d.score) ? d.score : null,
      createdUtc: Number.isSafeInteger(d.created_utc) ? d.created_utc : null
    });
    if (items.length >= limit) break;
  }
  return { ok: true, inspectedCount: listing.children.length, output: { handle, ...bounded(items) } };
}
