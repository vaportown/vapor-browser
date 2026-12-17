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
    if (typeof params.text !== "string") {
      return { ok: false, reason: "Parameter text must be a string." };
    }
    const trimmed = params.text.trim();
    if (!trimmed) {
      return { ok: false, reason: "Bluesky post text cannot be empty." };
    }
    const rawLen = codepointLength(params.text);
    if (rawLen > 300) {
      return {
        ok: false,
        reason: "Bluesky post text exceeds the 300-character limit (" + rawLen + " chars)."
      };
    }
    if (dom.signedOut === true) {
      return { ok: false, reason: "Bluesky session appears signed out." };
    }
    if (dom.modalAlreadyOpen === true) {
      return { ok: false, reason: "A Bluesky composer modal is already open on this tab; close it before preparing a new post." };
    }
    if (dom.composeButtonPresent !== true) {
      return { ok: false, reason: "Bluesky compose button was not found or is disabled." };
    }
    return {
      ok: true,
      resolved: { text: trimmed },
      summaryDetail: "Publish Bluesky post: \"" + truncatePreview(trimmed, 96) + "\""
    };
  }

  if (mode === "verify_readback") {
    const dom = (payload && (payload.domReadback || payload.dom)) || payload || {};
    const onBskyOrigin = dom.onBskyOrigin === true;
    const modalStillOpen = dom.modalStillOpen === true;
    const errorToast = String(dom.errorToast || "").trim();
    const successToast = String(dom.successToast || "").trim();
    const toastText = String(dom.toastText || "").trim();
    const matchedRkey = String(dom.matchedRkey || "").trim();
    const matchedPermalink = String(dom.matchedPermalink || "").trim();
    const hasPositive = onBskyOrigin && dom.modalStillOpen === false && /^your post was sent(?:[.!]?\s+view(?: posts?)?)?[.!]?$/i.test(successToast);

    if (errorToast) {
      if (successToast || /\byour posts? (?:was|were) sent\b/i.test(errorToast)) {
        return {
          status: "unknown",
          output: null,
          reason: "Conflicting readback after Bluesky post dispatch: error toast \"" + errorToast + "\" alongside positive confirmation."
        };
      }
      return {
        status: "unknown",
        output: null,
        reason: "Bluesky could not confirm post submission. " + errorToast
      };
    }
    if (modalStillOpen) {
      return { status: "unknown", output: null, reason: "The Bluesky composer remained open after submission." };
    }
    if (hasPositive) {
      return {
        status: "applied",
        output: {
          rkey: matchedRkey || null,
          permalink: matchedPermalink || null,
          toastText: successToast || toastText || null
        }
      };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Bluesky did not confirm publishing the post."
    };
  }

  return { ok: false, reason: "unsupported_mode" };
}

