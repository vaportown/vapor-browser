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
    const fromArticleUrl = extractStatusFromUrl(dom.matchingPermalink || "");
    const directArticleId = typeof dom.matchingArticleId === "string" && /^\d+$/.test(dom.matchingArticleId.trim())
      ? dom.matchingArticleId.trim()
      : "";
    const createdId = (fromToastUrl && fromToastUrl.tweetId) ||
      (fromArticleUrl && fromArticleUrl.tweetId) ||
      directArticleId || "";
    const permalink = (fromToastUrl && fromToastUrl.permalink) ||
      (fromArticleUrl && fromArticleUrl.permalink) || null;
    const wantedSnippet = text.trim().slice(0, 64);
    const snippetMatched = wantedSnippet.length > 0 &&
      typeof dom.matchingSnippet === "string" &&
      dom.matchingSnippet.includes(wantedSnippet);
    const sentToastMatched = typeof dom.toastText === "string" &&
      /your post was sent|your reply was sent|reply was sent|post was sent/i.test(dom.toastText);

    if ((createdId.length > 0 && createdId !== targetTweetId) || snippetMatched || sentToastMatched) {
      return {
        status: "applied",
        output: {
          tweetId: createdId && createdId !== targetTweetId ? createdId : null,
          inReplyToId: targetTweetId,
          permalink,
          text
        }
      };
    }
    const composerError = typeof dom.composerError === "string" ? dom.composerError.trim() : "";
    if (composerError.length > 0 && dom.composerOpen === true) {
      return { status: "absent", output: null, reason: composerError };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Readback did not observe a created reply or validation error."
    };
  }

  return { ok: false, reason: "Unsupported transform mode for x.reply.create@1." };
}
