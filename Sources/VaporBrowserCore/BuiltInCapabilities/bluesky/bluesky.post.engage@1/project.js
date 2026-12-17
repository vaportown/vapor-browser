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
  const handle = typeof params.handle === "string" ? params.handle : "";
  const rkey = typeof params.rkey === "string" ? params.rkey : "";
  const action = typeof params.action === "string" ? params.action.trim().toLowerCase() : "";

  if (mode === "verify_preflight") {
    const dom = (payload && typeof payload.dom === "object" && payload.dom) ? payload.dom : payload;
    if (!isCanonicalBskyHandle(handle)) {
      return { ok: false, reason: "Parameter handle must be a lowercase Bluesky handle without @ (for example ada.bsky.social)." };
    }
    if (!isValidRkey(rkey)) {
      return { ok: false, reason: "Parameter rkey must be a valid ATProto post record key." };
    }
    if (!["like", "unlike", "repost", "unrepost"].includes(action)) {
      return { ok: false, reason: "Parameter action must be one of like, unlike, repost, or unrepost." };
    }
    if (dom.signedOut === true) {
      return { ok: false, reason: "Bluesky session appears signed out." };
    }
    if (dom.urlMatchesTarget !== true) {
      return { ok: false, reason: "Active Bluesky tab URL does not match /profile/" + handle + "/post/" + rkey + "." };
    }
    if (dom.anchorCount !== 1) {
      return { ok: false, reason: "Expected a single anchor post for @" + handle + " on the thread page (found " + String(dom.anchorCount || 0) + ")." };
    }
    if (action === "like" || action === "unlike") {
      if (dom.likeButtonPresent !== true) {
        return { ok: false, reason: "Bluesky like button was not found or is disabled on the anchor post." };
      }
      if (action === "like" && dom.likeState === "liked") {
        return { ok: false, reason: "Post " + rkey + " by @" + handle + " is already liked." };
      }
      if (action === "unlike" && dom.likeState === "unliked") {
        return { ok: false, reason: "Post " + rkey + " by @" + handle + " is not currently liked." };
      }
    } else {
      if (dom.repostButtonPresent !== true) {
        return { ok: false, reason: "Bluesky repost button was not found or is disabled on the anchor post." };
      }
      if (action === "repost" && dom.repostActive === true) {
        return { ok: false, reason: "Post " + rkey + " by @" + handle + " is already reposted." };
      }
      if (action === "unrepost" && dom.repostActive === false) {
        return { ok: false, reason: "Post " + rkey + " by @" + handle + " is not currently reposted." };
      }
    }
    return {
      ok: true,
      resolved: { handle, rkey, action },
      summaryDetail: action + " Bluesky post https://bsky.app/profile/" + handle + "/post/" + rkey
    };
  }

  if (mode === "verify_readback") {
    const dom = (payload && (payload.domReadback || payload.dom)) || payload || {};
    const urlMatchesTarget = dom.urlMatchesTarget === true;
    const anchorFound = dom.anchorFound === true;
    const errorToast = String(dom.errorToast || "").trim();
    const repostMenuOpen = dom.repostMenuOpen === true;
    let applied = false;
    let indeterminate = false;

    if (urlMatchesTarget && anchorFound) {
      if (action === "like") applied = dom.likeState === "liked";
      else if (action === "unlike") applied = dom.likeState === "unliked";
      else if (action === "repost") {
        if (!repostMenuOpen && dom.repostActive === true) applied = true;
        else if (!repostMenuOpen && dom.repostActive === null) indeterminate = true;
      } else if (action === "unrepost") {
        if (!repostMenuOpen && dom.repostActive === false) applied = true;
        else if (!repostMenuOpen && dom.repostActive === null) indeterminate = true;
      }
    }

    if (errorToast) {
      if (applied) {
        return {
          status: "unknown",
          output: null,
          reason: "Conflicting readback after Bluesky " + action + ": error toast \"" + errorToast + "\" alongside updated state."
        };
      }
      return {
        status: "unknown",
        output: null,
        reason: "Bluesky could not confirm " + action + ". " + errorToast
      };
    }
    if (applied) {
      return {
        status: "applied",
        output: {
          handle,
          rkey,
          action,
          permalink: "https://bsky.app/profile/" + handle + "/post/" + rkey
        }
      };
    }
    if (indeterminate) {
      return {
        status: "unknown",
        output: null,
        reason: "Repost menu closed, but active repost highlight could not be confirmed from DOM styles."
      };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Bluesky post engagement state could not be confirmed as '" + action + "' after dispatch."
    };
  }

  return { ok: false, reason: "unsupported_mode" };
}

