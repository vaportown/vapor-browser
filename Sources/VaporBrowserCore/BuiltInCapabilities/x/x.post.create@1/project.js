function extractStatusFromUrl(raw) {
  if (typeof raw !== "string") return null;
  const m = raw.trim().match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
  if (!m) return null;
  return {
    permalink: "https://x.com/" + m[1] + "/status/" + m[2],
    tweetId: m[2]
  };
}

function extractCreatedIdFromDispatch(dispatchResponse) {
  if (!dispatchResponse || typeof dispatchResponse !== "object") return null;
  const gqlResult =
    dispatchResponse.data &&
    dispatchResponse.data.create_tweet &&
    dispatchResponse.data.create_tweet.tweet_results &&
    dispatchResponse.data.create_tweet.tweet_results.result;
  if (gqlResult && typeof gqlResult === "object") {
    const id = String(gqlResult.rest_id || "").trim();
    const userLegacy =
      gqlResult.core &&
      gqlResult.core.user_results &&
      gqlResult.core.user_results.result &&
      gqlResult.core.user_results.result.legacy;
    const handle = userLegacy && typeof userLegacy.screen_name === "string" ? userLegacy.screen_name.trim() : "";
    if (/^\d+$/.test(id)) {
      return {
        tweetId: id,
        permalink: handle ? ("https://x.com/" + handle + "/status/" + id) : null
      };
    }
  }
  const directId = String(dispatchResponse.tweetId || dispatchResponse.rest_id || dispatchResponse.id || "").trim();
  if (/^\d+$/.test(directId)) {
    const linkInfo = extractStatusFromUrl(dispatchResponse.permalink || "");
    return {
      tweetId: directId,
      permalink: linkInfo ? linkInfo.permalink : null
    };
  }
  return null;
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const composedText = typeof params.text === "string" ? params.text : "";

  if (envelope.mode === "verify_preflight") {
    const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
    const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
    const attachmentCount = typeof raw.attachmentCount === "number" ? raw.attachmentCount : 0;
    const trimmed = composedText.trim();
    if (trimmed.length === 0 && attachmentCount === 0) {
      return { ok: false, reason: "Provide non-empty post text or at least one local media attachment." };
    }
    if (trimmed.length > 25000) {
      return { ok: false, reason: "Post text exceeds the 25,000-character limit." };
    }
    if (dom.composerPresent === false) {
      return { ok: false, reason: "X post composer is not mounted on the page." };
    }
    if (attachmentCount > 0 && dom.fileInputPresent === false) {
      return { ok: false, reason: "X composer media file input is not available on the page." };
    }
    return { ok: true };
  }

  if (envelope.mode === "verify_readback") {
    const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
    const dispatchResponse =
      (raw.dispatchResponse && typeof raw.dispatchResponse === "object" ? raw.dispatchResponse : null) ||
      (raw.fetch && raw.fetch.body && typeof raw.fetch.body === "object" ? raw.fetch.body : null) ||
      (raw.fetch && typeof raw.fetch === "object" ? raw.fetch : null);
    const dom =
      (raw.domReadback && typeof raw.domReadback === "object" ? raw.domReadback : null) ||
      (raw.readbackDom && typeof raw.readbackDom === "object" ? raw.readbackDom : null) ||
      (raw.dom && typeof raw.dom === "object" ? raw.dom : null) ||
      raw;

    const fromDispatch = extractCreatedIdFromDispatch(dispatchResponse);
    const fromToastUrl = extractStatusFromUrl(dom.toastStatusUrl || "");
    const fromArticleUrl = extractStatusFromUrl(dom.matchingPermalink || "");
    const directArticleId = typeof dom.matchingArticleId === "string" && /^\d+$/.test(dom.matchingArticleId.trim())
      ? dom.matchingArticleId.trim()
      : "";

    const tweetId =
      (fromDispatch && fromDispatch.tweetId) ||
      (fromToastUrl && fromToastUrl.tweetId) ||
      (fromArticleUrl && fromArticleUrl.tweetId) ||
      directArticleId ||
      "";
    const permalink =
      (fromDispatch && fromDispatch.permalink) ||
      (fromToastUrl && fromToastUrl.permalink) ||
      (fromArticleUrl && fromArticleUrl.permalink) ||
      null;

    const wantedSnippet = composedText.trim().slice(0, 64);
    const snippetMatched =
      wantedSnippet.length > 0 &&
      typeof dom.matchingSnippet === "string" &&
      dom.matchingSnippet.includes(wantedSnippet);
    const sentToastMatched =
      typeof dom.toastText === "string" &&
      /your post was sent|post was sent/i.test(dom.toastText) &&
      dom.composerOpen === false;

    if (tweetId.length > 0 || snippetMatched || sentToastMatched) {
      return {
        status: "applied",
        output: {
          tweetId: tweetId.length > 0 ? tweetId : null,
          permalink,
          text: composedText
        }
      };
    }

    const composerError = typeof dom.composerError === "string" ? dom.composerError.trim() : "";
    const dispatchError = dispatchResponse && typeof dispatchResponse.validationError === "string"
      ? dispatchResponse.validationError.trim()
      : "";
    if ((composerError.length > 0 && dom.composerOpen === true) || dispatchError.length > 0) {
      return {
        status: "absent",
        output: null,
        reason: composerError || dispatchError
      };
    }

    return {
      status: "unknown",
      output: null,
      reason: "Readback did not observe a created status link or validation error."
    };
  }

  return { ok: false, reason: "Unsupported transform mode for x.post.create@1." };
}
