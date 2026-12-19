const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const route = value => clean(value).match(/^\/(?:([\w.]+)\/)?(p|reel)\/([\w-]{1,32})\/?$/);

function goal(params) {
  const shortcode = typeof params.shortcode === "string" ? params.shortcode.trim() : "";
  if (!/^[\w-]{1,32}$/.test(shortcode)) return { error: "Enter the shortcode from the Instagram post link." };
  if (!clean(params.text)) return { error: "Comment text must not be empty." };
  if (typeof params.text !== "string" || params.text.length > 2200) return { error: "Instagram comments are limited to 2,200 characters." };
  return { shortcode };
}

function postOwner(dom, shortcode) {
  const refs = Array.isArray(dom.references) ? dom.references : [];
  const routes = [dom.pathname, ...refs].map(route);
  if (!refs.length || routes.some(r => !r || r[3] !== shortcode)) return null;
  const owners = new Set(routes.map(r => r[1]).filter(Boolean).map(name => name.toLowerCase()));
  if (username(dom.describedAuthor)) owners.add(dom.describedAuthor.toLowerCase());
  return owners.size === 1 ? Array.from(owners)[0] : "";
}

function preflight(params, dom) {
  const want = goal(params);
  if (want.error) return fail(want.error);
  const { shortcode } = want;
  if (dom.signIn === true) return fail("Sign in to Instagram in this profile first.");
  if (dom.unavailable === true) return fail("Instagram shows this post as unavailable.");
  if (dom.dialog === true) return fail("Close the open Instagram dialog first.");
  const author = postOwner(dom, shortcode);
  if (author === null) return fail("Active Instagram tab is not post " + shortcode + ".");
  if (!author) return fail("Instagram did not show one author for post " + shortcode + ".");
  const viewers = Array.isArray(dom.viewers) ? dom.viewers.filter(username) : [];
  if (viewers.length !== 1) return fail("Instagram did not show which account is signed in.");
  if (dom.commentsLimited === true) return fail("Comments on post " + shortcode + " are limited or turned off.");
  if (dom.composers !== 1 || dom.composerDisabled === true) return fail("The Instagram comment box is not available on post " + shortcode + ".");
  if (dom.composerEmpty !== true) return fail("The Instagram comment box already holds a draft. Clear it first.");
  if (dom.duplicateVisible !== false) {
    return fail(dom.duplicateVisible === true
      ? "Post " + shortcode + " already shows a comment with the same text. Change the text or check the post."
      : "Instagram did not report whether post " + shortcode + " already shows this comment.");
  }
  return {
    ok: true, resolved: { author, viewerHandle: viewers[0] },
    summaryDetail: "Comment on @" + author + "'s Instagram post " + shortcode + " as @" + viewers[0]
  };
}

function readback(params, dom) {
  const want = goal(params);
  if (want.error) return { status: "unknown", output: null, reason: want.error };
  const { shortcode } = want;
  const refs = Array.isArray(dom.references) ? dom.references : [];
  if ([dom.pathname, ...refs].some(value => route(value)?.[3] !== shortcode)) {
    return { status: "unknown", output: null, reason: "Active Instagram tab left post " + shortcode + " before readback completed." };
  }
  // The fill step refused a post that already showed this text, so one match is the new comment.
  const matches = Number.isSafeInteger(dom.matchCount) ? dom.matchCount : -1;
  if (matches > 1) return { status: "unknown", output: null, reason: "Instagram shows more than one matching comment. Check the post." };
  const found = matches === 1 && dom.byViewer === true;
  const cleared = dom.composerPresent === true && dom.composerCleared === true;
  const error = clean(dom.errorText);
  if (error) {
    if (found || cleared) return { status: "unknown", output: null, reason: "Instagram showed an error and a posted comment together: " + error };
    if (dom.composerHoldsText === true) return { status: "absent", output: null, reason: "Instagram rejected the comment: " + error };
    return { status: "unknown", output: null, reason: "Instagram showed an error: " + error };
  }
  // A locked box that keeps the text can still be posting, so only an editable box shows the click did not submit.
  if (matches === 0 && dom.composerHoldsText === true && dom.composerLocked !== false) {
    return { status: "unknown", output: null, reason: "The comment box still holds the text and is locked. Instagram may still be posting the comment." };
  }
  if (matches === 0 && dom.composerHoldsText === true) {
    return { status: "absent", output: null, reason: "Post did not submit the Instagram comment: the text is still in the comment box." };
  }
  if (found && cleared) return { status: "applied", output: { posted: true, shortcode, url: origin + "/p/" + shortcode + "/" } };
  return {
    status: "unknown", output: null,
    reason: found ? "The comment appeared, but the comment box did not clear." :
      matches === 1 ? "A matching comment appeared, but Instagram did not show it under your account." :
      cleared ? "The comment box cleared, but the comment was not visible yet." : "Could not verify whether the Instagram comment was posted."
  };
}

export function transform({ mode, params = {}, payload } = {}) {
  if (mode === "verify_preflight") {
    if (payload?.origin !== undefined && payload.origin !== origin) return fail("Use Instagram for this action.");
    return preflight(params, payload?.dom ?? {});
  }
  if (mode === "verify_readback") return readback(params, payload?.domReadback ?? payload?.dom ?? payload ?? {});
  return fail("unsupported_mode");
}
