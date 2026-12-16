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

export function transform({ mode, params = {}, payload }) {
  const { handle } = params;
  if (!validHandle(handle)) return { ok: false, reason: "Provide a lowercase handle without @." };
  const path = "/api/v1/user/" + handle + "/public_profile";
  if (mode === "project_dom") {
    if (payload?.origin !== "https://substack.com" || payload.pathname !== "/@" + handle || payload.signedOut !== false
        || !validHandle(payload.viewer) || !text(payload.name)) return { ok: false };
    return {
      ok: true, inspectedCount: 1, output: {
        id: null, handle, name: text(payload.name), bio: null, photoUrl: null,
        roughSubscribers: null, publications: null, subscriptionsCount: null, url: "https://substack.com/@" + handle
      }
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
  const id = identifier(body?.id);
  if (!id || !text(body.name) || text(body.handle).toLowerCase() !== handle || body.profile_disabled === true
      || !Array.isArray(body.publicationUsers)) {
    return { ok: false, reason: "Substack returned no matching profile." };
  }
  const publications = [];
  for (const entry of body.publicationUsers) {
    const publicationId = identifier(entry?.publication_id);
    if (!publicationId || !text(entry.publication?.name)) return { ok: false };
    if (entry.publication.id != null && identifier(entry.publication.id) !== publicationId) return { ok: false };
    if (entry.user_id != null && identifier(entry.user_id) !== id) return { ok: false };
    publications.push({
      id: publicationId, name: text(entry.publication.name), subdomain: text(entry.publication.subdomain),
      role: text(entry.role), isPrimary: entry.is_primary === true
    });
  }
  return {
    ok: true, inspectedCount: 1,
    output: {
      id, handle, name: text(body.name), bio: text(body.bio), photoUrl: publicLink(body.photo_url),
      roughSubscribers: count(body.rough_num_free_subscribers_int), publications,
      subscriptionsCount: Array.isArray(body.subscriptions) && !body.subscriptionsTruncated ? body.subscriptions.length : null,
      url: "https://substack.com/@" + handle
    }
  };
}
