const origin = "https://news.ycombinator.com";
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const failure = reason => ({ ok: false, reason });
const actions = {
  upvote: { field: "vote", from: ["none"], to: "upvoted", label: "Upvote" },
  unvote: { field: "vote", from: ["upvoted"], to: "none", label: "Remove the upvote from" },
  favorite: { field: "saved", from: ["unsaved"], to: "saved", label: "Favorite" },
  unfavorite: { field: "saved", from: ["saved"], to: "unsaved", label: "Unfavorite" }
};
const blockers = {
  own: "Hacker News does not let you vote on your own items.",
  closed: "Hacker News shows no vote arrow on this item. Voting may be closed.",
  locked: "Hacker News no longer offers unvote for this item.",
  downvoted: "Remove the downvote on Hacker News first."
};

export function transform({ mode, params = {}, payload } = {}) {
  const { id, action } = params;
  const plan = actions[action];
  if (!/^\d{1,12}$/.test(clean(id)) || !plan) return failure("Enter a numeric Hacker News item ID and upvote, unvote, favorite, or unfavorite.");
  if (mode === "verify_preflight") {
    const page = payload?.dom;
    if (page?.notice === "blocked") return failure("Hacker News is limiting requests. Wait a minute, then try again.");
    if (payload?.origin !== origin || page?.origin !== origin || page.pathname !== "/item" || page.itemParam !== id || page.op !== "item") {
      return failure("Open the requested Hacker News item.");
    }
    if (page.signedOut !== false || !/^[\w-]{2,15}$/.test(clean(page.viewerName)) ||
        payload.viewerHandle !== "@" + page.viewerName) {
      return failure("Sign in to Hacker News in this profile and retry.");
    }
    const item = page.item;
    if (!item || item.id !== id || !["story", "comment"].includes(item.kind)) return failure("Open the requested Hacker News item.");
    if (item.marker) return failure("This Hacker News item is " + clean(item.marker).replace(/[[\]]/g, "").toLowerCase() + ". Choose another item.");
    const state = page[plan.field];
    if (state === plan.to || (action === "upvote" && state === "locked")) {
      return failure("The item already shows this " + (plan.field === "vote" ? "vote" : "favorite") + " state.");
    }
    if (plan.field === "vote" && blockers[state]) return failure(blockers[state]);
    if (!plan.from.includes(state)) return failure("Check the item’s current vote and favorite controls before retrying.");
    const target = item.kind === "story" ? "story " + id + " (“" + clean(item.title).slice(0, 80) + "”)"
      : "comment " + id + (item.author ? " by " + item.author : "");
    return {
      ok: true,
      resolved: { viewerName: page.viewerName, itemKind: item.kind },
      summaryDetail: plan.label + " Hacker News " + target + " as " + page.viewerName
    };
  }
  if (mode === "verify_readback") {
    const page = payload?.domReadback;
    if (page?.origin !== origin || page.itemStatus !== 200 || page.viewerMatches !== true || page.itemId !== id ||
        page[plan.field] !== plan.to) {
      return { status: "unknown", output: page?.notice ? { reason: page.notice } : null };
    }
    return { status: "applied", output: { id, action, [plan.field === "vote" ? "vote" : "favorite"]: plan.to } };
  }
  return failure("Unsupported Hacker News engagement operation.");
}
