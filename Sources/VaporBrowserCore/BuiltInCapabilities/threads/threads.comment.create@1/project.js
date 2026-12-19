const origin = "https://www.threads.com";
const fail = reason => ({ ok: false, reason });
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const code = value => typeof value === "string" && /^[\w-]{1,32}$/.test(value);
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const route = value => typeof value === "string" ? value.match(/^\/@([\w.]{1,30})\/post\/([\w-]{1,32})\/?$/) : null;
const stamp = value => typeof value === "string" &&
  /^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])T(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-]\d\d:?\d\d)$/.test(value);

function target(params) {
  const handle = typeof params.handle === "string" ? params.handle.trim().replace(/^@/, "") : "";
  const shortcode = typeof params.shortcode === "string" ? params.shortcode.trim() : "";
  if (!username(handle)) return { error: "Enter the post author's Threads username without @." };
  if (!code(shortcode)) return { error: "Enter the shortcode from the Threads link." };
  if (!clean(params.text)) return { error: "Reply text must not be empty." };
  if (Array.from(params.text).length > 500) return { error: "Threads replies are limited to 500 characters." };
  return { handle: handle.toLowerCase(), shortcode };
}

const samePost = (goal, path) => {
  const match = route(path);
  return Boolean(match) && match[1].toLowerCase() === goal.handle && match[2] === goal.shortcode;
};

function preflight(params, dom) {
  const goal = target(params);
  if (goal.error) return fail(goal.error);
  if (dom.signIn === true) return fail("Sign in to Threads in this profile before replying.");
  if (dom.unavailable === true) return fail("Threads shows this post as unavailable.");
  if (dom.dialog === true) return fail("Close the open Threads dialog before replying.");
  const refs = Array.isArray(dom.references) ? dom.references : [];
  if (!samePost(goal, dom.pathname) || !refs.every(path => samePost(goal, path))) {
    return fail("Active Threads tab is not the post " + goal.shortcode + " by @" + goal.handle + ".");
  }
  if (!username(dom.viewerHandle)) return fail("Threads did not show which account is signed in.");
  if (dom.cards !== 1 || !stamp(dom.createdAt)) return fail("Threads did not show exactly one post " + goal.shortcode + " on this page.");
  if (dom.replyControls !== 1) return fail("The Reply control is not available on post " + goal.shortcode + ".");
  if (dom.duplicateVisible !== false) {
    return fail(dom.duplicateVisible === true ? "You already have a reply with this text on the page. Change the text or check the post."
      : "Threads did not report whether a reply with this text is already visible.");
  }
  const viewerHandle = dom.viewerHandle.toLowerCase();
  return {
    ok: true,
    resolved: { viewerHandle, targetCreatedAt: dom.createdAt },
    summaryDetail: "Reply to @" + goal.handle + "'s Threads post " + goal.shortcode + " as @" + viewerHandle
  };
}

function readback(params, dom) {
  const goal = target(params);
  if (goal.error) return { status: "unknown", output: null, reason: goal.error };
  if (!samePost(goal, dom.pathname)) return { status: "unknown", output: null, reason: "Active Threads tab left the post before readback completed." };
  const count = Number.isSafeInteger(dom.matchCount) ? dom.matchCount : -1;
  const error = clean(dom.errorText);
  const open = dom.dialogOpen === true;
  if (error) {
    // An error with the text still in the composer shows this reply stopped. Anything else needs a person to look.
    if (open && dom.composerHoldsText === true && count === 0) return { status: "absent", output: null, reason: "Threads rejected the reply: " + error };
    return { status: "unknown", output: null, reason: "Threads showed an error: " + error };
  }
  if (count > 1) return { status: "unknown", output: null, reason: "Threads shows more than one matching reply. Check the post." };
  const reply = route(dom.replyPath);
  if (!open && count === 1 && reply && reply[1].toLowerCase() === String(params.viewerHandle || "")) {
    const author = reply[1].toLowerCase();
    return {
      status: "applied",
      output: { replied: true, inReplyTo: origin + "/@" + goal.handle + "/post/" + goal.shortcode, author, shortcode: reply[2], url: origin + "/@" + author + "/post/" + reply[2] }
    };
  }
  if (open && dom.composerHoldsText === true && count === 0) {
    return { status: "absent", output: null, reason: "Post did not send the reply: the text is still in the composer." };
  }
  return {
    status: "unknown", output: null,
    reason: open ? "The reply composer is still open. Check the post." : "The composer closed, but the reply was not visible yet."
  };
}

export function transform({ mode, params = {}, payload } = {}) {
  if (mode === "verify_preflight") {
    if (payload?.origin !== undefined && payload.origin !== origin) return fail("Use Threads to reply to this post.");
    return preflight(params, payload?.dom ?? {});
  }
  if (mode === "verify_readback") return readback(params, payload?.domReadback ?? payload?.dom ?? payload ?? {});
  return fail("unsupported_mode");
}
