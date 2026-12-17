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
  const action = typeof params.action === "string" ? params.action.trim().toLowerCase() : "";

  if (mode === "verify_preflight") {
    const dom = (payload && typeof payload.dom === "object" && payload.dom) ? payload.dom : payload;
    if (!isCanonicalBskyHandle(handle)) {
      return { ok: false, reason: "Parameter handle must be a lowercase Bluesky handle without @ (for example ada.bsky.social)." };
    }
    if (action !== "follow" && action !== "unfollow") {
      return { ok: false, reason: "Parameter action must be follow or unfollow." };
    }
    if (dom.signedOut === true) {
      return { ok: false, reason: "Bluesky session appears signed out." };
    }
    if (dom.urlMatchesTarget !== true) {
      return { ok: false, reason: "Active Bluesky tab URL does not match /profile/" + handle + "." };
    }
    const viewerHandle = normalizeViewerHandle(dom.viewerHandle || payload.viewerHandle || "");
    if (dom.isOwnProfile === true || (viewerHandle && viewerHandle === handle)) {
      return { ok: false, reason: "Cannot " + action + " your own Bluesky profile (@" + handle + ")." };
    }
    if (action === "follow") {
      if (dom.unfollowBtnPresent === true) {
        return { ok: false, reason: "Already following @" + handle + " on Bluesky." };
      }
      if (dom.followBtnPresent !== true) {
        return { ok: false, reason: "Follow button was not found or is disabled on @" + handle + "'s profile." };
      }
    } else {
      if (dom.followBtnPresent === true) {
        return { ok: false, reason: "Not currently following @" + handle + " on Bluesky." };
      }
      if (dom.unfollowBtnPresent !== true) {
        return { ok: false, reason: "Unfollow button was not found or is disabled on @" + handle + "'s profile." };
      }
    }
    return {
      ok: true,
      resolved: { handle, action },
      summaryDetail: (action === "follow" ? "Follow" : "Unfollow") + " @" + handle + " on Bluesky"
    };
  }

  if (mode === "verify_readback") {
    const dom = (payload && (payload.domReadback || payload.dom)) || payload || {};
    const urlMatchesTarget = dom.urlMatchesTarget === true;
    const errorToast = String(dom.errorToast || "").trim();
    const applied = urlMatchesTarget && (
      (action === "follow" && dom.unfollowBtnPresent === true && dom.followBtnPresent !== true) ||
      (action === "unfollow" && dom.followBtnPresent === true && dom.unfollowBtnPresent !== true)
    );
    if (errorToast) {
      if (applied) {
        return {
          status: "unknown",
          output: null,
          reason: "Conflicting readback after Bluesky " + action + ": error toast \"" + errorToast + "\" alongside button flip."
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
          action,
          following: action === "follow",
          permalink: "https://bsky.app/profile/" + handle
        }
      };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Bluesky profile follow state could not be confirmed as '" + action + "' after dispatch."
    };
  }

  return { ok: false, reason: "unsupported_mode" };
}

