const origin = "https://www.reddit.com";
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const failure = reason => ({ ok: false, reason });
const unknown = { status: "unknown", output: null };

function sameViewer(payload, page) {
  return payload?.origin === origin && page?.origin === origin && page.signedOut === false &&
    page.error === false && /^t2_[a-z0-9]{1,32}$/i.test(page.viewerId) &&
    payload.viewerHandle === "@" + page.viewerId;
}

function sameThread(page, subreddit, postId) {
  const path = clean(page?.pathname).match(/^\/r\/(\w+)\/comments\/([a-z0-9]+)(?:\/[\w-]*)?\/?$/i);
  return path && page.origin === origin && path[1].toLowerCase() === subreddit.toLowerCase() &&
    path[2] === postId && page.id === "t3_" + postId && page.owner === page.viewerId &&
    clean(page.subreddit).toLowerCase() === subreddit.toLowerCase() && clean(page.title);
}

export function transform({ mode, params = {}, payload } = {}) {
  const { subreddit, postId, text } = params;
  if (!/^\w{2,32}$/.test(clean(subreddit)) || !/^[a-z0-9]{4,16}$/.test(clean(postId)) ||
      !clean(text) || text.length > 10000) {
    return failure("Enter a subreddit, a post ID without t3_, and a comment up to 10,000 characters.");
  }
  if (mode === "verify_preflight") {
    const page = payload?.dom;
    if (!sameViewer(payload, page) || !/^[\w-]{2,40}$/.test(clean(page.viewerName))) {
      return failure("Check the signed-in Reddit profile and retry.");
    }
    if (!sameThread(page, subreddit, postId)) return failure("Open the requested Reddit thread.");
    if (!["ready", "collapsed"].includes(page.composer) || page.duplicate !== false) {
      return failure("Check the Reddit thread for a matching comment and open an empty top-level comment editor.");
    }
    return {
      ok: true,
      resolved: {
        viewerId: page.viewerId, viewerName: page.viewerName, postTitle: page.title,
        expandComposer: page.composer === "collapsed" ? "yes" : "no"
      },
      summaryDetail: "Comment as u/" + page.viewerName + " on r/" + subreddit + " post " + postId + " (“" + page.title.slice(0, 80) + "”)"
    };
  }
  if (mode === "verify_readback") {
    const page = payload?.domReadback;
    const link = clean(page?.permalink).match(/^\/r\/(\w+)\/comments\/([a-z0-9]+)\/[\w-]+\/([a-z0-9]+)\/?$/i);
    if (!sameThread(page, subreddit, postId) || page.signedOut !== false || page.fresh !== true || page.error !== false ||
        page.actorMatches !== true || page.authorMatches !== true || !link ||
        link[1].toLowerCase() !== subreddit.toLowerCase() || link[2] !== postId ||
        page.commentId !== "t1_" + link[3]) return unknown;
    return { status: "applied", output: { commentId: page.commentId, postId, subreddit, url: origin + page.permalink } };
  }
  return failure("Unsupported Reddit comment operation.");
}
