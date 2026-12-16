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

  if (mode === "verify_preflight") {
    const dom = (payload && typeof payload.dom === "object" && payload.dom) ? payload.dom : payload;
    if (!isCanonicalBskyHandle(handle)) {
      return { ok: false, reason: "Parameter handle must be a lowercase Bluesky handle without @ (for example ada.bsky.social)." };
    }
    if (!isValidRkey(rkey)) {
      return { ok: false, reason: "Parameter rkey must be a valid ATProto post record key." };
    }
    if (dom.signedOut === true) {
      return { ok: false, reason: "Bluesky session appears signed out." };
    }
    if (dom.urlMatchesTarget !== true) {
      return { ok: false, reason: "Active Bluesky tab URL does not match /profile/" + handle + "/post/" + rkey + "." };
    }
    const viewerHandle = normalizeViewerHandle(dom.viewerHandle || payload.viewerHandle || "");
    if (!viewerHandle) {
      return { ok: false, reason: "Unable to verify signed-in Bluesky handle before deleting post." };
    }
    if (viewerHandle !== handle) {
      return { ok: false, reason: "Refusing to delete post by @" + handle + ": signed-in profile is @" + viewerHandle + "." };
    }
    if (dom.anchorCount !== 1) {
      return { ok: false, reason: "Expected a single anchor post for @" + handle + " on the thread page (found " + String(dom.anchorCount || 0) + ")." };
    }
    if (dom.menuButtonPresent !== true) {
      return { ok: false, reason: "Post options button (postDropdownBtn) was not found or is disabled on the anchor post." };
    }
    return {
      ok: true,
      resolved: { handle, rkey },
      summaryDetail: "Delete Bluesky post https://bsky.app/profile/" + handle + "/post/" + rkey
    };
  }

  if (mode === "verify_readback") {
    const dom = (payload && (payload.domReadback || payload.dom)) || payload || {};
    const onBskyOrigin = dom.onBskyOrigin === true;
    const confirmModalOpen = dom.confirmModalOpen === true;
    const anchorStillVisible = dom.anchorStillVisible === true;
    const errorToast = String(dom.errorToast || "").trim();
    const positive = onBskyOrigin && !confirmModalOpen && !anchorStillVisible &&
      (dom.deletedToast === true || dom.deletedBanner === true || dom.navigatedAway === true);

    if (errorToast) {
      if (positive) {
        return {
          status: "unknown",
          output: null,
          reason: "Conflicting readback after Bluesky post deletion: error toast \"" + errorToast + "\" alongside deletion confirmation."
        };
      }
      return {
        status: "absent",
        output: null,
        reason: "Bluesky rejected post deletion: " + errorToast
      };
    }
    if (confirmModalOpen) {
      return {
        status: "absent",
        output: null,
        reason: "Bluesky delete confirmation modal remained open."
      };
    }
    if (positive) {
      return {
        status: "applied",
        output: {
          handle,
          rkey,
          deleted: true,
          permalink: "https://bsky.app/profile/" + handle + "/post/" + rkey
        }
      };
    }
    return {
      status: "unknown",
      output: null,
      reason: "Bluesky post deletion could not be confirmed in readback."
    };
  }

  return { ok: false, reason: "unsupported_mode" };
}

