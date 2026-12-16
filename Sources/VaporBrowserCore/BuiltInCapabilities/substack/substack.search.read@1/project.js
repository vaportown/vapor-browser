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

function publicationURL(pub) {
  const domain = text(pub.subdomain);
  if (/^[a-z0-9][a-z0-9-]{0,62}$/.test(domain)) return "https://" + domain + ".substack.com";
  return null;
}

export function transform({ mode, params = {}, payload }) {
  const limit = params.maxItems ?? 20;
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
    return { ok: false, reason: "Set maxItems to an integer from 1 to 100." };
  }

  const query = text(params.query);
  const tab = params.tab ?? "top";
  if (!query || !["top", "notes", "posts", "publications"].includes(tab)) {
    return { ok: false, reason: "Provide search terms and select a Substack search tab." };
  }
  const path = (tab === "publications" ? "/api/v1/publication/search?query=" : "/api/v1/top/search?query=")
    + encodeURIComponent(query);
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
  if (tab === "publications") {
    if (!Array.isArray(body?.results)) return { ok: false };
    const items = [];
    for (const entry of body.results.slice(0, limit)) {
      const pub = entry?.publication ?? entry;
      const id = identifier(pub?.id);
      if (!id || !text(pub.name)) return { ok: false };
      items.push({
        id, name: text(pub.name), subdomain: text(pub.subdomain), authorName: text(pub.author_name),
        description: text(pub.hero_text) || text(pub.description), url: publicLink(pub.base_url) || publicationURL(pub)
      });
    }
    return { ok: true, inspectedCount: body.results.length, output: { query, tab, count: items.length, hasMore: typeof body.more === "boolean" ? body.more : null, items } };
  }
  if (!Array.isArray(body?.items)) return { ok: false, reason: "Substack returned no matching search results." };
  const items = readerItems(body.items, limit, tab);
  if (!items) return { ok: false, reason: "Substack returned an unrecognized search result." };
  return {
    ok: true, inspectedCount: body.items.length,
    output: { query, tab, count: items.length, nextCursor: text(body.nextCursor) || null, items }
  };
}
