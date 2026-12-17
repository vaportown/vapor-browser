const ALLOWED_ACTIONS = new Set(["like", "unlike", "repost", "unrepost", "bookmark", "unbookmark"]);

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const tweetId = String(params.tweetId || "").trim();
  const action = String(params.action || "").trim().toLowerCase();

  if (envelope.mode === "verify_preflight") {
    if (!/^\d+$/.test(tweetId)) {
      return { ok: false, reason: "tweetId must be a numeric X status identifier." };
    }
    if (!ALLOWED_ACTIONS.has(action)) {
      return { ok: false, reason: "action must be one of: like, unlike, repost, unrepost, bookmark, unbookmark." };
    }
    const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
    const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
    if (dom.tweetFound !== true) {
      return { ok: false, reason: "Target post " + tweetId + " was not found on the page." };
    }
    if (action === "like") {
      if (dom.liked === true) return { ok: false, reason: "Post " + tweetId + " is already liked." };
      if (dom.hasLikeControl === false) return { ok: false, reason: "Like control is unavailable on post " + tweetId + "." };
    } else if (action === "unlike") {
      if (dom.liked === false) return { ok: false, reason: "Post " + tweetId + " is not currently liked." };
    } else if (action === "repost") {
      if (dom.reposted === true) return { ok: false, reason: "Post " + tweetId + " is already reposted." };
      if (dom.hasRepostControl === false) return { ok: false, reason: "Repost control is unavailable on post " + tweetId + "." };
    } else if (action === "unrepost") {
      if (dom.reposted === false) return { ok: false, reason: "Post " + tweetId + " is not currently reposted." };
    } else if (action === "bookmark") {
      if (dom.bookmarked === true) return { ok: false, reason: "Post " + tweetId + " is already bookmarked." };
      if (dom.hasBookmarkControl === false) return { ok: false, reason: "Bookmark control is unavailable on post " + tweetId + "." };
    } else if (action === "unbookmark") {
      if (dom.bookmarked === false) return { ok: false, reason: "Post " + tweetId + " is not currently bookmarked." };
    }
    return { ok: true };
  }

  if (envelope.mode === "verify_readback") {
    const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
    const dom = (raw.domReadback && typeof raw.domReadback === "object" ? raw.domReadback : null) ||
      (raw.readbackDom && typeof raw.readbackDom === "object" ? raw.readbackDom : null) ||
      (raw.dom && typeof raw.dom === "object" ? raw.dom : null) ||
      raw;
    if (dom.tweetFound !== true) {
      return { status: "unknown", output: null, reason: "Target post was not observable during readback." };
    }
    const applied =
      (action === "like" && dom.liked === true) ||
      (action === "unlike" && dom.liked === false) ||
      (action === "repost" && dom.reposted === true) ||
      (action === "unrepost" && dom.reposted === false) ||
      (action === "bookmark" && dom.bookmarked === true) ||
      (action === "unbookmark" && dom.bookmarked === false);
    const errText = typeof dom.errorText === "string" ? dom.errorText.trim() : "";
    if (applied) {
      if (errText) return { status: "unknown", output: null, reason: errText };
      return {
        status: "applied",
        output: {
          tweetId,
          action,
          liked: Boolean(dom.liked),
          reposted: Boolean(dom.reposted),
          bookmarked: Boolean(dom.bookmarked)
        }
      };
    }
    if (errText.length > 0) {
      return { status: "absent", output: null, reason: errText };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Engagement state transition for '" + action + "' was not observed."
    };
  }

  return { ok: false, reason: "Unsupported transform mode for x.post.engage@1." };
}
