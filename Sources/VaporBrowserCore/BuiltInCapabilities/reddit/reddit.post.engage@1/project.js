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
  const { subreddit, postId, action } = params;
  const states = { upvote: "upvote", downvote: "downvote", unvote: "none", save: "saved", unsave: "unsaved" };
  if (!/^\w{2,32}$/.test(clean(subreddit)) || !/^[a-z0-9]{4,16}$/.test(clean(postId)) ||
      !Object.keys(states).includes(action)) return failure("Choose a Reddit post and a vote or save action.");
  const expectedState = states[action];
  if (mode === "verify_preflight") {
    const page = payload?.dom;
    if (!sameViewer(payload, page)) return failure("Check the signed-in Reddit profile and retry.");
    if (!sameThread(page, subreddit, postId)) return failure("Open the requested Reddit thread.");
    const saving = action === "save" || action === "unsave";
    const known = saving ? ["saved", "unsaved"] : ["upvote", "downvote", "none"];
    if (page.ready !== true || !known.includes(page.state) || page.state === expectedState) {
      return failure("Check the post’s current vote or saved state before retrying.");
    }
    const resolved = { viewerId: page.viewerId, postTitle: page.title, expectedState, branch: saving ? "save" : "vote" };
    if (!saving) {
      resolved.voteButton = action === "unvote" ? page.state : action;
      resolved.pressedBefore = action === "unvote" ? "true" : "false";
      resolved.previousState = page.state;
    }
    const label = { upvote: "Upvote", downvote: "Downvote", unvote: "Remove the vote from", save: "Save", unsave: "Unsave" };
    return {
      ok: true, resolved,
      summaryDetail: label[action] + " r/" + subreddit + " post " + postId + " (“" + page.title.slice(0, 80) + "”)"
    };
  }
  if (mode === "verify_readback") {
    const page = payload?.domReadback;
    if (!sameThread(page, subreddit, postId) || page.signedOut !== false || page.actorMatches !== true ||
        page.error !== false || page.ready !== true || page.state !== expectedState) return unknown;
    return { status: "applied", output: { id: page.id, postId, subreddit, action, state: page.state } };
  }
  return failure("Unsupported Reddit post operation.");
}
