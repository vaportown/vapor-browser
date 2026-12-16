const origin = "https://www.reddit.com";
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const failure = reason => ({ ok: false, reason });
const unknown = { status: "unknown", output: null };

function sameViewer(payload, page) {
  return payload?.origin === origin && page?.origin === origin && page.signedOut === false &&
    page.error === false && /^t2_[a-z0-9]{1,32}$/i.test(page.viewerId) &&
    payload.viewerHandle === "@" + page.viewerId;
}

function sameProfile(page, handle) {
  const target = handle.toLowerCase();
  return page?.origin === origin && clean(page.pathname).replace(/\/$/, "").toLowerCase() === "/user/" + target &&
    clean(page.heading).toLowerCase() === target && ["main", "aside"].includes(page.profileArea) &&
    /^[\w-]{2,40}$/.test(clean(page.viewerName)) && page.viewerName.toLowerCase() !== target;
}

export function transform({ mode, params = {}, payload } = {}) {
  const { handle, action } = params;
  if (!/^[\w-]{2,40}$/.test(clean(handle)) || !["follow", "unfollow"].includes(action)) {
    return failure("Enter a Reddit username without u/ and choose follow or unfollow.");
  }
  if (mode === "verify_preflight") {
    const page = payload?.dom;
    if (!sameViewer(payload, page)) return failure("Check the signed-in Reddit profile and retry.");
    if (!sameProfile(page, handle) || page.state !== action) {
      return failure("Open the requested Reddit profile and check its Follow or Unfollow button.");
    }
    return {
      ok: true,
      resolved: { viewerId: page.viewerId, viewerName: page.viewerName, profileArea: page.profileArea },
      summaryDetail: (action === "follow" ? "Follow" : "Unfollow") + " u/" + handle + " as u/" + page.viewerName
    };
  }
  if (mode === "verify_readback") {
    const page = payload?.domReadback;
    if (!sameProfile(page, handle) || page.signedOut !== false || page.actorMatches !== true ||
        page.error !== false || page.state !== (action === "follow" ? "unfollow" : "follow")) return unknown;
    return { status: "applied", output: { handle, action, following: action === "follow" } };
  }
  return failure("Unsupported Reddit follow operation.");
}
