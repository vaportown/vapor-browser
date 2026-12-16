function extractStatusFromUrl(raw) {
  if (typeof raw !== "string") return null;
  const m = raw.trim().match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
  if (!m) return null;
  return { permalink: "https://x.com/" + m[1] + "/status/" + m[2], tweetId: m[2] };
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const quotedTweetId = String(params.tweetId || "").trim();
  const text = typeof params.text === "string" ? params.text : "";

  if (envelope.mode === "verify_preflight") {
    if (!/^\d+$/.test(quotedTweetId)) {
      return { ok: false, reason: "tweetId must be a numeric X status identifier." };
    }
    const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
    const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
    const attachmentCount = typeof raw.attachmentCount === "number" ? raw.attachmentCount : 0;
    if (text.trim().length === 0 && attachmentCount === 0) {
      return { ok: false, reason: "Provide non-empty quote commentary or at least one local media attachment." };
    }
    if (text.trim().length > 25000) {
      return { ok: false, reason: "Quote text exceeds the 25,000-character limit." };
    }
    if (dom.tweetFound !== true) {
      return { ok: false, reason: "Target post " + quotedTweetId + " was not found on the page." };
    }
    if (dom.repostControlEnabled !== true) {
      return { ok: false, reason: "Quote-posting is disabled on post " + quotedTweetId + "." };
    }
    return { ok: true };
  }

  if (envelope.mode === "verify_readback") {
    const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
    const dom = (raw.domReadback && typeof raw.domReadback === "object" ? raw.domReadback : null) ||
      (raw.readbackDom && typeof raw.readbackDom === "object" ? raw.readbackDom : null) ||
      (raw.dom && typeof raw.dom === "object" ? raw.dom : null) ||
      raw;
    const fromToastUrl = extractStatusFromUrl(dom.toastStatusUrl || "");
    const createdId = (fromToastUrl && fromToastUrl.tweetId) || "";
    const permalink = (fromToastUrl && fromToastUrl.permalink) || null;
    const sentToastMatched = typeof dom.toastText === "string" &&
      /your post was sent|post was sent/i.test(dom.toastText) &&
      dom.dialogOpen === false;

    if ((createdId.length > 0 && createdId !== quotedTweetId) || sentToastMatched) {
      return {
        status: "applied",
        output: {
          tweetId: createdId && createdId !== quotedTweetId ? createdId : null,
          quotedTweetId,
          permalink,
          text
        }
      };
    }
    const composerError = typeof dom.composerError === "string" ? dom.composerError.trim() : "";
    if (composerError.length > 0 && dom.dialogOpen === true) {
      return { status: "absent", output: null, reason: composerError };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Readback did not observe a created quote post or validation error."
    };
  }

  return { ok: false, reason: "Unsupported transform mode for x.post.quote@1." };
}
