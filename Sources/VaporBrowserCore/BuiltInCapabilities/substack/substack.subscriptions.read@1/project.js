function text(value) {
  return typeof value === "string" ? value.trim() : "";
}

function identifier(value) {
  if (Number.isSafeInteger(value) && value > 0) return String(value);
  return typeof value === "string" && /^[1-9]\d{0,19}$/.test(value) ? value : null;
}

function publicationURL(pub) {
  const domain = text(pub.subdomain);
  if (/^[a-z0-9][a-z0-9-]{0,62}$/.test(domain)) return "https://" + domain + ".substack.com";
  return null;
}

export function transform({ mode, params = {}, payload }) {
  const limit = params.maxItems ?? 50;
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
    return { ok: false, reason: "Set maxItems to an integer from 1 to 100." };
  }

  const { publication } = params;
  if (publication !== undefined && (typeof publication !== "string" || !/^[a-z0-9][a-z0-9-]{0,62}$/.test(publication))) {
    return { ok: false, reason: "Use the lowercase publication subdomain without .substack.com." };
  }
  const path = "/api/v1/subscriptions/page_v2";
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
  if (!Array.isArray(body?.subscriptions) || !Array.isArray(body.publications)) {
    return { ok: false, reason: "Substack returned no subscription list." };
  }
  const publications = new Map();
  for (const pub of body.publications) {
    const id = identifier(pub?.id);
    if (!id || publications.has(id)) return { ok: false };
    publications.set(id, pub);
  }
  const items = [];
  for (const subscription of body.subscriptions) {
    const publicationId = identifier(subscription?.publication_id);
    const pub = publications.get(publicationId);
    if (!pub || !text(pub.name) || !text(pub.subdomain)) {
      return { ok: false, reason: "A subscription has no matching publication." };
    }
    if (publication && text(pub.subdomain) !== publication) continue;
    if (items.length >= limit) continue;
    items.push({
      publicationId, name: text(pub.name), subdomain: text(pub.subdomain), url: publicationURL(pub),
      membershipState: text(subscription.membership_state) || null
    });
  }
  return {
    ok: true, inspectedCount: body.subscriptions.length,
    output: { count: items.length, totalCount: body.subscriptions.length, items }
  };
}
