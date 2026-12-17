function isCanonicalBskyHandle(raw) {
  if (typeof raw !== "string") return false;
  if (raw.length === 0 || raw.length > 128) return false;
  const trimmed = raw.trim();
  if (trimmed !== raw) return false;
  return /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/.test(raw);
}

function isValidRkey(raw) {
  if (typeof raw !== "string") return false;
  return /^[A-Za-z0-9_-]{5,64}$/.test(raw);
}

function normalizeViewerHandle(raw) {
  if (typeof raw !== "string") return "";
  let s = raw.trim();
  if (!s) return "";
  if (s.startsWith("https://bsky.app/profile/")) {
    s = s.slice("https://bsky.app/profile/".length);
  } else if (s.startsWith("/profile/")) {
    s = s.slice("/profile/".length);
  }
  while (s.startsWith("@") || s.startsWith("/")) {
    s = s.slice(1);
  }
  const slash = s.indexOf("/");
  if (slash >= 0) s = s.slice(0, slash);
  const q = s.indexOf("?");
  if (q >= 0) s = s.slice(0, q);
  return s.toLowerCase();
}

function truncatePreview(text, maxLen) {
  const s = String(text || "").replace(/\s+/g, " ").trim();
  return s.length <= maxLen ? s : (s.slice(0, maxLen - 1) + "…");
}

function codepointLength(text) {
  return Array.from(String(text || "")).length;
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "invalid_envelope" };
  }
  const mode = envelope.mode;
  const params = envelope.params || {};
  const payload = envelope.payload || {};

  if (mode === "verify_preflight") {
    const dom = (payload && typeof payload.dom === "object" && payload.dom) ? payload.dom : payload;
    const rawPosts = params.posts;
    if (!Array.isArray(rawPosts)) {
      return { ok: false, reason: "Parameter posts must be a JSON string array containing 2 to 25 posts." };
    }
    if (rawPosts.length < 2 || rawPosts.length > 25) {
      return {
        ok: false,
        reason: "A Bluesky thread requires between 2 and 25 posts (got " + rawPosts.length + "). Use bluesky.post.create@1 for a single post."
      };
    }
    const cleaned = [];
    for (let i = 0; i < rawPosts.length; i += 1) {
      if (typeof rawPosts[i] !== "string") {
        return { ok: false, reason: "Thread post #" + (i + 1) + " must be a string." };
      }
      const trimmed = rawPosts[i].trim();
      if (!trimmed) {
        return { ok: false, reason: "Thread post #" + (i + 1) + " cannot be empty." };
      }
      const rawLen = codepointLength(rawPosts[i]);
      if (rawLen > 300) {
        return {
          ok: false,
          reason: "Thread post #" + (i + 1) + " exceeds the 300-character Bluesky limit (" + rawLen + " chars)."
        };
      }
      cleaned.push(trimmed);
    }
    if (dom.signedOut === true) {
      return { ok: false, reason: "Bluesky session appears signed out." };
    }
    if (dom.modalAlreadyOpen === true) {
      return { ok: false, reason: "A Bluesky composer modal is already open on this tab; close it before preparing a thread." };
    }
    if (dom.composeButtonPresent !== true) {
      return { ok: false, reason: "Bluesky compose button was not found or is disabled." };
    }
    const firstPreview = truncatePreview(cleaned[0], 72);
    const lastPreview = truncatePreview(cleaned[cleaned.length - 1], 72);
    return {
      ok: true,
      resolved: { posts: cleaned },
      summaryDetail: "Publish " + cleaned.length + "-post Bluesky thread: 1) \"" + firstPreview + "\" ... " + cleaned.length + ") \"" + lastPreview + "\""
    };
  }

  if (mode === "verify_readback") {
    const dom = (payload && (payload.domReadback || payload.dom)) || payload || {};
    const posts = Array.isArray(params.posts) ? params.posts : [];
    const postCount = posts.length;
    const onBskyOrigin = dom.onBskyOrigin === true;
    const modalStillOpen = dom.modalStillOpen === true;
    const errorToast = String(dom.errorToast || "").trim();
    const successToast = String(dom.successToast || "").trim();
    const toastText = String(dom.toastText || "").trim();
    const matchedRkey = String(dom.matchedRkey || "").trim();
    const matchedPermalink = String(dom.matchedPermalink || "").trim();
    const hasPositive = onBskyOrigin && dom.modalStillOpen === false && /^your posts were sent(?:[.!]?\s+view(?: posts?)?)?[.!]?$/i.test(successToast);

    if (errorToast) {
      if (successToast || /\byour posts? (?:was|were) sent\b/i.test(errorToast)) {
        return {
          status: "unknown",
          output: null,
          reason: "Conflicting readback after Bluesky thread dispatch: error toast \"" + errorToast + "\" alongside positive confirmation."
        };
      }
      return {
        status: "unknown",
        output: null,
        reason: "Bluesky could not confirm thread submission. " + errorToast
      };
    }
    if (modalStillOpen) {
      return { status: "unknown", output: null, reason: "The Bluesky composer remained open after submission." };
    }
    if (hasPositive) {
      return {
        status: "applied",
        output: {
          postCount,
          rkey: matchedRkey || null,
          permalink: matchedPermalink || null,
          toastText: successToast || toastText || null
        }
      };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Bluesky did not confirm publishing the thread."
    };
  }

  return { ok: false, reason: "unsupported_mode" };
}

