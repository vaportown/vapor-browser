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

export function transform({ mode, params = {}, payload }) {
  const { noteId, handle } = params;
  if (typeof noteId !== "string" || !identifier(noteId) || (handle !== undefined && !validHandle(handle))) {
    return { ok: false, reason: "Use the digits after c- and a lowercase author handle without @." };
  }
  const path = "/api/v1/reader/comment/" + noteId;
  if (mode === "project_dom") {
    if (!handle || payload?.origin !== "https://substack.com" || payload.signedOut !== false || !validHandle(payload.viewer)
        || payload.pathname !== "/@" + handle + "/note/c-" + noteId
        || !Array.isArray(payload.items) || payload.items.length !== 1) return { ok: false };
    const target = note(payload.items[0]?.comment);
    if (!target || target.id !== noteId || target.authorHandle !== handle || !target.text) return { ok: false };
    return {
      ok: true, inspectedCount: 1,
      output: { note: target, canReply: null, parentCount: null, parents: null }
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
  const row = body?.item;
  const target = row?.type === "comment" ? note(row.comment, row.publication) : null;
  if (!target || target.id !== noteId || (handle && target.authorHandle !== handle)) {
    return { ok: false, reason: "Substack returned no matching note." };
  }
  const parents = (row.parentComments ?? []);
  if (!Array.isArray(parents)) return { ok: false };
  const thread = parents.map(parent => note(parent));
  if (thread.some(parent => !parent)) return { ok: false };
  return {
    ok: true, inspectedCount: 1 + parents.length,
    output: { note: target, canReply: typeof row.canReply === "boolean" ? row.canReply : null,
      parentCount: thread.length, parents: thread }
  };
}
