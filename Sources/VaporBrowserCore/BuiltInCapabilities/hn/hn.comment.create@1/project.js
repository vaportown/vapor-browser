const origin = "https://news.ycombinator.com";
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const failure = reason => ({ ok: false, reason });
// HN shows these pages in place of a redirect when it refuses a comment.
const refusals = { rate_limited: true, expired_form: true, closed: true };

function samePage(payload, page, id) {
  return payload?.origin === origin && page?.origin === origin && page.pathname === "/item" &&
    page.itemParam === id && page.op === "item";
}

export function transform({ mode, params = {}, payload } = {}) {
  const { id, text } = params;
  if (!/^\d{1,12}$/.test(clean(id)) || typeof text !== "string" || !text.trim() || text.length > 10000) {
    return failure("Enter a numeric Hacker News item ID and a comment up to 10,000 characters.");
  }
  if (mode === "verify_preflight") {
    const page = payload?.dom;
    if (page?.notice === "blocked") return failure("Hacker News is limiting requests. Wait a minute, then try again.");
    if (!samePage(payload, page, id)) return failure("Open the requested Hacker News item.");
    if (page.signedOut !== false || !/^[\w-]{2,15}$/.test(clean(page.viewerName)) ||
        payload.viewerHandle !== "@" + page.viewerName) {
      return failure("Sign in to Hacker News in this profile and retry.");
    }
    const item = page.item;
    if (!item || item.id !== id || !["story", "comment"].includes(item.kind)) return failure("Open the requested Hacker News item.");
    if (item.marker) return failure("This Hacker News item is " + clean(item.marker).replace(/[[\]]/g, "").toLowerCase() + ". Choose another item.");
    if (page.form === null) return failure("Hacker News shows no reply form for this item. It may be closed to new comments.");
    if (page.duplicate === false && page.checkedAllPages !== true) {
      return failure("This discussion is too long to check for the same comment. Check the item on Hacker News first.");
    }
    if (page.form !== "ready" || page.duplicate !== false ||
        !(item.kind === "story" ? page.submitLabel === "add comment" : page.submitLabel === "reply")) {
      return failure("Clear the draft in the reply form and check the item for the same comment before retrying.");
    }
    const target = item.kind === "story" ? "story " + id + " (“" + clean(item.title).slice(0, 80) + "”)"
      : "comment " + id + (item.author ? " by " + item.author : "");
    return {
      ok: true,
      resolved: { viewerName: page.viewerName, itemKind: item.kind, submitLabel: page.submitLabel },
      summaryDetail: "Comment as " + page.viewerName + " on Hacker News " + target
    };
  }
  if (mode === "verify_readback") {
    const page = payload?.domReadback;
    if (page?.origin !== origin || page.pending !== false) return { status: "unknown", output: null };
    const matches = Array.isArray(page.matches) ? page.matches : [];
    const listed = page.listStatus === 200 && page.op === "threads" && page.viewerMatches === true;
    if (listed && matches.length === 1 && matches[0]?.fresh === true && /^\d{1,12}$/.test(clean(matches[0].id))) {
      const commentId = matches[0].id;
      return { status: "applied", output: { commentId, parentId: id, author: page.viewer, url: origin + "/item?id=" + commentId } };
    }
    // A refusal page is conclusive unless the comments page shows the comment anyway.
    if (refusals[page.notice] === true && (!listed || matches.length === 0)) {
      return { status: "absent", output: { reason: page.notice } };
    }
    return { status: "unknown", output: page.notice ? { reason: page.notice } : null };
  }
  return failure("Unsupported Hacker News comment operation.");
}
