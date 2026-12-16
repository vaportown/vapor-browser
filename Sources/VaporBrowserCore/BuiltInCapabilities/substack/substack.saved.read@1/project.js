function text(value) {
  return typeof value === "string" ? value.trim() : "";
}

function identifier(value) {
  if (Number.isSafeInteger(value) && value > 0) return String(value);
  return typeof value === "string" && /^[1-9]\d{0,19}$/.test(value) ? value : null;
}

function publicLink(value) {
  if (typeof value !== "string") return null;
  const url = value.split(/[?#]/, 1)[0];
  return /^https:\/\/[a-z0-9][a-z0-9.-]*\.[a-z]+(?:\/[^\s\\]*)?$/i.test(url) ? url : null;
}

function count(value) {
  return Number.isSafeInteger(value) && value >= 0 ? value : null;
}

export function transform({ mode, params = {}, payload }) {
  const limit = params.maxItems ?? 20;
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
    return { ok: false, reason: "Set maxItems to an integer from 1 to 100." };
  }

  const tab = params.tab ?? "saved";
  if (!["inbox", "saved"].includes(tab)) return { ok: false };
  const path = "/api/v1/inbox/top?inboxType=" + tab + "&limit=" + limit;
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
  if (!Array.isArray(body?.posts) || !Array.isArray(body.publications)) {
    return { ok: false, reason: "Substack returned no matching inbox." };
  }
  const publications = new Map();
  for (const pub of body.publications) {
    const id = identifier(pub?.id);
    if (!id || publications.has(id)) return { ok: false };
    publications.set(id, pub);
  }
  const items = [];
  for (const row of body.posts.slice(0, limit)) {
    const id = identifier(row?.id);
    const title = text(row?.title) || text(row?.social_title);
    const url = publicLink(row?.canonical_url);
    if (!id || (!title && !url)) return { ok: false, reason: "Substack returned an unrecognized inbox post." };
    const pub = publications.get(identifier(row.publication_id));
    items.push({
      id, title, url, subtitle: text(row.subtitle) || text(row.search_engine_description),
      postDate: text(row.post_date), audience: text(row.audience),
      publicationName: text(pub?.name), authorName: text(pub?.author_name), restacks: count(row.restacks)
    });
  }
  return {
    ok: true, inspectedCount: body.posts.length,
    output: { tab, count: items.length, hasMore: typeof body.more === "boolean" ? body.more : null, cursor: text(body.cursor) || null, items }
  };
}
