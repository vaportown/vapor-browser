function text(value) {
  return typeof value === "string" ? value.trim() : "";
}

function identifier(value) {
  if (Number.isSafeInteger(value) && value > 0) return String(value);
  return typeof value === "string" && /^[1-9]\d{0,19}$/.test(value) ? value : null;
}

function count(value) {
  return Number.isSafeInteger(value) && value >= 0 ? value : null;
}

function byId(rows) {
  const result = new Map();
  if (!Array.isArray(rows)) return result;
  for (const row of rows) {
    const id = identifier(row?.id);
    if (id) result.set(id, row);
  }
  return result;
}

export function transform({ mode, params = {}, payload }) {
  const limit = params.maxItems ?? 25;
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
    return { ok: false, reason: "Set maxItems to an integer from 1 to 100." };
  }

  const filter = params.filter ?? "all";
  if (!["all", "replies", "restacks"].includes(filter)) return { ok: false };
  const path = "/api/v1/activity-feed-web?filter=" + filter;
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
  if (body?.filter !== filter || !Array.isArray(body.activityItems)) {
    return { ok: false, reason: "Substack returned no matching activity list." };
  }
  const users = byId(body.users);
  const comments = byId(body.comments);
  const posts = byId(body.posts);
  const items = [];
  for (const activity of body.activityItems.slice(0, limit)) {
    const id = text(activity?.id) || identifier(activity?.id);
    if (!id || !text(activity.type)) return { ok: false, reason: "Substack returned an unrecognized activity." };
    const senderId = Array.isArray(activity.recent_sender_ids) ? activity.recent_sender_ids[0] : null;
    const sender = users.get(identifier(senderId));
    const comment = comments.get(identifier(activity.comment_id ?? activity.target_comment_id));
    const post = posts.get(identifier(activity.target_post_id));
    items.push({
      id, type: text(activity.type), senderCount: count(activity.sender_count),
      actorHandle: text(sender?.handle) || null, actorName: text(sender?.name),
      text: text(comment?.body) || text(post?.title), createdAt: text(activity.created_at) || text(activity.updated_at)
    });
  }
  return {
    ok: true, inspectedCount: body.activityItems.length,
    output: { filter, count: items.length, hasMore: typeof body.more === "boolean" ? body.more : null, items }
  };
}
