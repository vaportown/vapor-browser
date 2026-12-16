function text(value) {
  return typeof value === "string" ? value.trim() : "";
}

function identifier(value) {
  if (Number.isSafeInteger(value) && value > 0) return String(value);
  return typeof value === "string" && /^[1-9]\d{0,19}$/.test(value) ? value : null;
}

function validHandle(value) {
  return typeof value === "string" && /^[a-z0-9][a-z0-9_-]{0,63}$/.test(value);
}

function count(value) {
  return Number.isSafeInteger(value) && value >= 0 ? value : null;
}

function publicLink(value) {
  if (typeof value !== "string") return null;
  const url = value.split(/[?#]/, 1)[0];
  return /^https:\/\/[a-z0-9][a-z0-9.-]*\.[a-z]+(?:\/[^\s\\]*)?$/i.test(url) ? url : null;
}

function note(comment, publication) {
  const id = identifier(comment?.id);
  const handle = text(comment?.handle).toLowerCase();
  if (!id || !validHandle(handle)) return null;
  return {
    id, entityKey: "c-" + id, type: "note",
    authorHandle: handle, authorName: text(comment.name),
    title: "", text: text(comment.body), url: "https://substack.com/@" + handle + "/note/c-" + id,
    createdAt: text(comment.date), publicationName: text(publication?.name) || null,
    metrics: {
      likes: count(comment.reaction_count), replies: count(comment.children_count), restacks: count(comment.restacks)
    }
  };
}

function post(row, publication) {
  const id = identifier(row?.id);
  const title = text(row?.title) || text(row?.social_title);
  const url = publicLink(row?.canonical_url);
  if (!id || (!title && !url)) return null;
  return {
    id, entityKey: "p-" + id, type: "post",
    authorHandle: null, authorName: text(publication?.author_name),
    title, text: text(row.subtitle) || text(row.search_engine_description), url,
    createdAt: text(row.post_date), publicationName: text(publication?.name) || null,
    metrics: {
      likes: count(row.reaction_count), replies: count(row.comment_count), restacks: count(row.restacks)
    }
  };
}

function readerItems(rows, limit, tab) {
  const seen = new Set();
  const items = [];
  for (const row of rows) {
    if (["userSuggestions", "chat", "profileSearchResults"].includes(row?.type)) continue;
    const item = row?.type === "comment" ? note(row.comment, row.publication)
      : row?.type === "post" ? post(row.post, row.publication) : null;
    if (!item) return null;
    if ((tab === "notes" && item.type !== "note") || (tab === "posts" && item.type !== "post")) continue;
    if (seen.has(item.entityKey)) continue;
    seen.add(item.entityKey);
    if (items.length < limit) items.push(item);
  }
  return items;
}

export function transform({ mode, params = {}, payload }) {
  const limit = params.maxItems ?? 20;
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
    return { ok: false, reason: "Set maxItems to an integer from 1 to 100." };
  }

  const tab = params.tab ?? "for-you";
  const cursor = params.cursor ?? "";
  if (!["following", "for-you"].includes(tab) || typeof cursor !== "string" || cursor.length > 1024) {
    return { ok: false, reason: "Select a feed tab and use its last cursor." };
  }
  const path = "/api/v1/reader/feed?tab=" + tab + "&type=base" + (cursor ? "&cursor=" + encodeURIComponent(cursor) : "");
  if (mode === "project_dom") {
    if (cursor || payload?.origin !== "https://substack.com" || !["/", "/home"].includes(payload.pathname)
        || payload.signedOut !== false || !validHandle(payload.viewer) || payload.tab !== tab || !Array.isArray(payload.items)) {
      return { ok: false };
    }
    const items = readerItems(payload.items, limit, tab);
    if (!items?.length) return { ok: false };
    return {
      ok: true, inspectedCount: payload.items.length,
      output: { tab, count: items.length, nextCursor: null, items, notesOnly: true }
    };
  }
  if (mode === "build_fetch") {
    if (payload?.origin !== "https://substack.com" || typeof payload.handle !== "string"
        || !/^@[a-z0-9][a-z0-9_-]{0,63}$/i.test(payload.handle) || payload.handle.toLowerCase() !== payload.subject) {
      return { ok: false, reason: "Sign in to Substack and open the reader." };
    }
    return { ok: true, method: "GET", path, headers: { accept: "application/json" } };
  }
  if (mode !== "project_network" || !Array.isArray(payload)) return { ok: false };
  const response = payload.findLast(row => row?.url === "https://substack.com" + path && row.method === "GET");
  const body = response?.status === 200 ? response.body : null;
  if (body?.error || body?.ok === false || (Array.isArray(body?.errors) ? body.errors.length : body?.errors)) {
    return { ok: false, reason: "Substack could not complete the request." };
  }
  if (!Array.isArray(body?.items)) return { ok: false, reason: "Substack returned no matching feed." };
  const items = readerItems(body.items, limit, tab);
  if (!items) return { ok: false, reason: "Substack returned an unrecognized feed item." };
  return {
    ok: true, inspectedCount: body.items.length,
    output: { tab, count: items.length, nextCursor: text(body.nextCursor) || null, items }
  };
}
