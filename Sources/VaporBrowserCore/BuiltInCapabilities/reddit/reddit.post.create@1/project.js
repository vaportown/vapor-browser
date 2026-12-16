const origin = "https://www.reddit.com";
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const failure = reason => ({ ok: false, reason });
const unknown = { status: "unknown", output: null };

function sameViewer(payload, page) {
  return payload?.origin === origin && page?.origin === origin && page.signedOut === false &&
    page.error === false && /^t2_[a-z0-9]{1,32}$/i.test(page.viewerId) &&
    payload.viewerHandle === "@" + page.viewerId;
}

export function transform({ mode, params = {}, payload } = {}) {
  const { subreddit, title, body = "" } = params;
  if (!/^\w{2,32}$/.test(clean(subreddit)) || !clean(title) || title.length > 300 || /[\r\n]/.test(title) ||
      typeof body !== "string" || body.length > 40000) {
    return failure("Enter a subreddit, a one-line title up to 300 characters, and an optional body up to 40,000 characters.");
  }
  const target = subreddit.toLowerCase();
  if (mode === "verify_preflight") {
    const page = payload?.dom;
    if (!sameViewer(payload, page)) return failure("Check the signed-in Reddit profile and retry.");
    if (clean(page.pathname).replace(/\/$/, "").toLowerCase() !== "/r/" + target + "/submit" ||
        clean(page.subreddit).toLowerCase() !== target) {
      return failure("Select the requested subreddit in the Reddit post editor.");
    }
    if (page.ready !== true || page.draft !== false) return failure("Open an empty Reddit text post editor.");
    return {
      ok: true,
      resolved: { viewerId: page.viewerId, subreddit },
      summaryDetail: "Publish to r/" + subreddit + " with the title “" + clean(title).slice(0, 120) + "”"
    };
  }
  if (mode === "verify_readback") {
    const page = payload?.domReadback;
    const route = clean(page?.pathname).match(/^\/r\/(\w+)\/comments\/([a-z0-9]+)(?:\/[\w-]*)?\/?$/i);
    if (!route || page.origin !== origin || page.signedOut !== false || page.actorMatches !== true || page.fresh !== true || page.error !== false ||
        page.visible !== true || route[1].toLowerCase() !== target || clean(page.subreddit).toLowerCase() !== target ||
        page.id !== "t3_" + route[2] || !clean(page.viewerId) || page.authorId !== page.viewerId ||
        page.title !== clean(title) || page.bodyMatches !== true) return unknown;
    return { status: "applied", output: { id: page.id, postId: route[2], subreddit, url: origin + page.pathname } };
  }
  return failure("Unsupported Reddit post operation.");
}
