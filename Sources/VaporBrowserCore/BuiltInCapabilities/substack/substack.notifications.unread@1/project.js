export function transform({ mode, params = {}, payload }) {
  const path = "/api/v1/activity/unread";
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
  if (!Number.isSafeInteger(body?.count) || body.count < 0) {
    return { ok: false, reason: "Substack returned no unread count." };
  }
  const max = Number.isSafeInteger(body.max) && body.max > 0 ? body.max : null;
  const lastViewedAt = typeof body.lastViewedAt === "string" && /^\d{4}-\d{2}-\d{2}T/.test(body.lastViewedAt)
    ? body.lastViewedAt : null;
  return { ok: true, inspectedCount: 1, output: { count: body.count, max, lastViewedAt } };
}
