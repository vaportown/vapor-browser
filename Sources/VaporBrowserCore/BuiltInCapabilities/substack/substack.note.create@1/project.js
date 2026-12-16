function validHandle(value) {
  return typeof value === "string" && /^[a-z0-9][a-z0-9_-]{0,63}$/.test(value);
}

export function transform({ mode, params = {}, payload }) {
  const length = typeof params.text === "string" ? Array.from(params.text).length : 0;
  if (!length || !params.text.trim() || length > 5000) {
    return { ok: false, reason: "Write a note of 1 to 5,000 characters." };
  }
  const dom = mode === "verify_preflight" ? payload?.dom : payload?.domReadback;
  const viewer = dom?.viewer;
  const live = dom?.origin === "https://substack.com" && ["/", "/home"].includes(dom.pathname)
    && validHandle(viewer) && dom.signedOut === false && dom.blocked === false;
  if (mode === "verify_preflight") {
    if (!live || payload?.origin !== dom.origin || typeof payload.viewerHandle !== "string"
        || payload.viewerHandle.toLowerCase() !== "@" + viewer || payload.viewerSubject !== "@" + viewer) {
      return { ok: false, reason: "Check the Substack tab and the signed-in profile, then prepare again." };
    }
    if (dom.createCount !== 1 || dom.duplicate !== false) {
      return { ok: false, reason: "Check for a matching note and a single Create button before trying again." };
    }
    return {
      ok: true, resolved: { viewer },
      summaryDetail: "Publish a note as @" + viewer + " (" + length + (length === 1 ? " character)" : " characters)")
    };
  }
  if (mode === "verify_readback") {
    if (!live || viewer !== dom.expectedViewer || dom.fresh !== true) return { status: "unknown", output: null };
    if (typeof dom.noteId !== "string" || !/^[1-9]\d{0,19}$/.test(dom.noteId)) return { status: "unknown", output: null };
    return {
      status: "applied",
      output: { viewer, noteId: dom.noteId, url: "https://substack.com/@" + viewer + "/note/c-" + dom.noteId }
    };
  }
  return { ok: false };
}
