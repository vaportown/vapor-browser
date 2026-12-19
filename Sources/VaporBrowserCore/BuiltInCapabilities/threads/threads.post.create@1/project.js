const origin = "https://www.threads.com";
const fail = reason => ({ ok: false, reason });
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const route = value => typeof value === "string" ? value.match(/^\/@([\w.]{1,30})\/post\/([\w-]{1,32})\/?$/) : null;

function checkText(params) {
  if (!clean(params.text)) return "Post text must not be empty.";
  if (Array.from(params.text).length > 500) return "Threads posts are limited to 500 characters.";
  return "";
}

function preflight(params, dom) {
  const error = checkText(params);
  if (error) return fail(error);
  if (dom.signIn === true) return fail("Sign in to Threads in this profile before posting.");
  if (dom.dialog === true) return fail("Close the open Threads dialog before posting.");
  if (dom.pathname !== "/") return fail("Open the Threads home page to post.");
  if (!username(dom.viewerHandle)) return fail("Threads did not show which account is signed in.");
  const openers = Array.isArray(dom.openers) ? dom.openers : [];
  if (dom.columns !== 1 || openers.length !== 1 || openers[0] !== "What’s new?") {
    return fail("Threads did not show one home composer. Close extra topic columns or try again.");
  }
  if (dom.duplicateVisible !== false) {
    return fail(dom.duplicateVisible === true ? "A post of yours with this text is already on the page. Change the text or check your profile."
      : "Threads did not report whether a post with this text is already visible.");
  }
  const viewerHandle = dom.viewerHandle.toLowerCase();
  if (!Array.isArray(dom.seenPosts) || !dom.seenPosts.every(code => typeof code === "string" && /^[\w-]{1,32}$/.test(code))) {
    return fail("Threads did not report which of your posts are already on the page.");
  }
  return { ok: true, resolved: { viewerHandle, seenPostIds: dom.seenPosts.join(",") }, summaryDetail: "Public Threads post as @" + viewerHandle };
}

function readback(params, dom) {
  const error = checkText(params);
  if (error) return { status: "unknown", output: null, reason: error };
  const count = Number.isSafeInteger(dom.matchCount) ? dom.matchCount : -1;
  const alert = clean(dom.errorText);
  const open = dom.dialogOpen === true;
  if (alert) {
    if (open && dom.composerHoldsText === true && count === 0) return { status: "absent", output: null, reason: "Threads rejected the post: " + alert };
    return { status: "unknown", output: null, reason: "Threads showed an error: " + alert };
  }
  if (count > 1) return { status: "unknown", output: null, reason: "Threads shows more than one matching post. Check your profile." };
  const post = route(dom.postPath);
  const seen = String(params.seenPostIds || "").split(",").filter(Boolean);
  if (!open && count === 1 && post && post[1].toLowerCase() === String(params.viewerHandle || "") && seen.includes(post[2])) {
    return { status: "unknown", output: null, reason: "The matching post was already on the page before posting. Check your profile." };
  }
  if (!open && count === 1 && post && post[1].toLowerCase() === String(params.viewerHandle || "")) {
    const author = post[1].toLowerCase();
    return { status: "applied", output: { posted: true, author, shortcode: post[2], url: origin + "/@" + author + "/post/" + post[2] } };
  }
  if (open && dom.composerHoldsText === true && count === 0) {
    return { status: "absent", output: null, reason: "Post did not publish: the text is still in the composer." };
  }
  return {
    status: "unknown", output: null,
    reason: open ? "The composer is still open. Check your profile." : "The composer closed, but the post was not visible yet. Check your profile."
  };
}

export function transform({ mode, params = {}, payload } = {}) {
  if (mode === "verify_preflight") {
    if (payload?.origin !== undefined && payload.origin !== origin) return fail("Use Threads to post.");
    return preflight(params, payload?.dom ?? {});
  }
  if (mode === "verify_readback") return readback(params, payload?.domReadback ?? payload?.dom ?? payload ?? {});
  return fail("unsupported_mode");
}
