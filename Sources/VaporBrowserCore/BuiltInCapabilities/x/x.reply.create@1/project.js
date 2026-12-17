function extractStatusFromUrl(raw) {
  if (typeof raw !== "string") return null;
  const m = raw.trim().match(/^(?:https:\/\/x\.com)?\/([A-Za-z0-9_]{1,30})\/status\/(\d+)(?:[/?#]|$)/i);
  if (!m) return null;
  return { permalink: "https://x.com/" + m[1] + "/status/" + m[2], tweetId: m[2] };
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const targetTweetId = String(params.tweetId || "").trim();
  const text = typeof params.text === "string" ? params.text : "";

  if (envelope.mode === "verify_preflight") {
    if (!/^\d+$/.test(targetTweetId)) {
      return { ok: false, reason: "tweetId must be a numeric X status identifier." };
    }
    const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
    const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
    const attachmentCount = typeof raw.attachmentCount === "number" ? raw.attachmentCount : 0;
    if (text.trim().length === 0 && attachmentCount === 0) {
      return { ok: false, reason: "Provide non-empty reply text or at least one local media attachment." };
    }
    if (text.trim().length > 25000) {
      return { ok: false, reason: "Reply text exceeds the 25,000-character limit." };
    }
    if (dom.tweetFound !== true) {
      return { ok: false, reason: "Target post " + targetTweetId + " was not found on the page." };
    }
    if (dom.replyComposerPresent !== true) {
      return { ok: false, reason: "Reply composer is not available on post " + targetTweetId + "." };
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
    const composerError = typeof dom.composerError === "string" ? dom.composerError.trim() : "";
    const toastText = typeof dom.toastText === "string" ? dom.toastText.trim() : "";
    const sentToastMatched = /^(?:your )?(?:post|reply) was sent(?:[.!]?\s+view(?: (?:post|reply))?)?[.!]?$/i.test(toastText);
    const created = fromToastUrl && fromToastUrl.tweetId !== targetTweetId ? fromToastUrl : null;
    if (dom.composerOpen === false && sentToastMatched) {
      if (composerError) return { status: "unknown", output: null, reason: composerError };
      return {
        status: "applied",
        output: {
          tweetId: created ? created.tweetId : null,
          inReplyToId: targetTweetId,
          permalink: created ? created.permalink : null,
          text
        }
      };
    }
    if (composerError) {
      const duplicate = /^(?:Whoops[!.]? You already said that|Duplicate status rejected by composer)[.!]?$/i;
      const rejected = dom.composerOpen === true && !fromToastUrl && duplicate.test(composerError)
        && (!toastText || duplicate.test(toastText));
      return { status: rejected ? "absent" : "unknown", output: null, reason: composerError };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Readback did not observe a created reply or validation error."
    };
  }

  return { ok: false, reason: "Unsupported transform mode for x.reply.create@1." };
}
