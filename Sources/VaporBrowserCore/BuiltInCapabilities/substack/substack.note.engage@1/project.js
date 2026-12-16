function validHandle(value) {
  return typeof value === "string" && /^[a-z0-9][a-z0-9_-]{0,63}$/.test(value);
}

const inverse = { like: "unlike", unlike: "like", save: "unsave", unsave: "save" };

export function transform({ mode, params = {}, payload }) {
  const { handle, noteId, action } = params;
  if (!validHandle(handle) || typeof noteId !== "string" || !/^[1-9]\d{0,19}$/.test(noteId)
      || typeof action !== "string" || !Object.hasOwn(inverse, action)) {
    return { ok: false, reason: "Provide a lowercase handle, a numeric note ID, and a listed action." };
  }
  const path = "/@" + handle + "/note/c-" + noteId;
  const dom = mode === "verify_preflight" ? payload?.dom : payload?.domReadback;
  const viewer = dom?.viewer;
  const live = dom?.origin === "https://substack.com" && dom.pathname === path && validHandle(viewer)
    && dom.signedOut === false && dom.blocked === false;
  if (mode === "verify_preflight") {
    if (!live || payload?.origin !== dom.origin || typeof payload.viewerHandle !== "string"
        || payload.viewerHandle.toLowerCase() !== "@" + viewer || payload.viewerSubject !== "@" + viewer) {
      return { ok: false, reason: "Check the Substack tab and the signed-in profile, then prepare again." };
    }
    if (dom.articleCount !== 1 || dom.controlCount !== 1 || dom.nextAction !== action) {
      return { ok: false, reason: "The note must show one matching control. Check the note and its current state." };
    }
    return {
      ok: true, resolved: { handle, noteId, action, viewer },
      summaryDetail: action[0].toUpperCase() + action.slice(1) + " note c-" + noteId + " by @" + handle + " as @" + viewer
    };
  }
  if (mode === "verify_readback") {
    if (!live || viewer !== dom.expectedViewer) return { status: "unknown", output: null };
    if (dom.articleCount !== 1 || dom.controlCount !== 1 || dom.nextAction !== inverse[action]) {
      return { status: "unknown", output: null };
    }
    return {
      status: "applied", output: { action, handle, noteId, viewer, url: "https://substack.com" + path }
    };
  }
  return { ok: false };
}
