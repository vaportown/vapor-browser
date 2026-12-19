const origin = "https://www.threads.com";
const fail = reason => ({ ok: false, reason });
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const code = value => typeof value === "string" && /^[\w-]{1,32}$/.test(value);
const route = value => typeof value === "string" ? value.match(/^\/@([\w.]{1,30})\/post\/([\w-]{1,32})\/?$/) : null;

function target(params) {
  const handle = typeof params.handle === "string" ? params.handle.trim().replace(/^@/, "") : "";
  const shortcode = typeof params.shortcode === "string" ? params.shortcode.trim() : "";
  const action = typeof params.action === "string" ? params.action.trim().toLowerCase() : "";
  if (!username(handle)) return { error: "Enter the post author's Threads username without @." };
  if (!code(shortcode)) return { error: "Enter the shortcode from the Threads link." };
  if (action !== "like" && action !== "unlike") return { error: "Choose like or unlike." };
  return { handle: handle.toLowerCase(), shortcode, action };
}

function samePost(goal, path) {
  const match = route(path);
  return Boolean(match) && match[1].toLowerCase() === goal.handle && match[2] === goal.shortcode;
}

function preflight(params, dom) {
  const goal = target(params);
  if (goal.error) return fail(goal.error);
  if (dom.signIn === true) return fail("Sign in to Threads in this profile before engaging.");
  if (dom.unavailable === true) return fail("Threads shows this post as unavailable.");
  if (dom.dialog === true) return fail("Close the open Threads dialog before engaging.");
  const refs = Array.isArray(dom.references) ? dom.references : [];
  if (!samePost(goal, dom.pathname) || !refs.every(path => samePost(goal, path))) {
    return fail("Active Threads tab is not the post " + goal.shortcode + " by @" + goal.handle + ".");
  }
  if (!username(dom.viewerHandle)) return fail("Threads did not show which account is signed in.");
  if (dom.cards !== 1) return fail("Threads did not show exactly one post " + goal.shortcode + " on this page.");
  if (dom.likeControls !== 1 || typeof dom.liked !== "boolean" || dom.likeDisabled === true) {
    return fail("The Like control is not available on post " + goal.shortcode + ".");
  }
  if (goal.action === "like" && dom.liked) return fail("Post " + goal.shortcode + " is already liked.");
  if (goal.action === "unlike" && !dom.liked) return fail("Post " + goal.shortcode + " is not liked.");
  const viewerHandle = dom.viewerHandle.toLowerCase();
  return {
    ok: true,
    resolved: { viewerHandle },
    summaryDetail: (goal.action === "like" ? "Like" : "Unlike") + " @" + goal.handle + "'s Threads post " + goal.shortcode +
      " as @" + viewerHandle
  };
}

function readback(params, dom) {
  const goal = target(params);
  if (goal.error) return { status: "unknown", output: null, reason: goal.error };
  if (!samePost(goal, dom.pathname)) return { status: "unknown", output: null, reason: "Active Threads tab left the post before readback completed." };
  if (dom.cards !== 1 || dom.likeControls !== 1 || typeof dom.liked !== "boolean") {
    return { status: "unknown", output: null, reason: "The post's like state was not readable after the click." };
  }
  const want = goal.action === "like";
  const error = typeof dom.errorText === "string" ? dom.errorText.trim() : "";
  if (error) return { status: "unknown", output: null, reason: "Threads showed an error: " + error };
  if (dom.liked === want) {
    return {
      status: "applied",
      output: { handle: goal.handle, shortcode: goal.shortcode, action: goal.action, liked: want, url: origin + "/@" + goal.handle + "/post/" + goal.shortcode }
    };
  }
  // The preflight saw the opposite state. Threads flips the icon when the click lands, so an unchanged icon means it did not.
  return { status: "absent", output: null, reason: "The like state did not change after the click." };
}

export function transform({ mode, params = {}, payload } = {}) {
  if (mode === "verify_preflight") {
    if (payload?.origin !== undefined && payload.origin !== origin) return fail("Use Threads to engage with this post.");
    return preflight(params, payload?.dom ?? {});
  }
  if (mode === "verify_readback") return readback(params, payload?.domReadback ?? payload?.dom ?? payload ?? {});
  return fail("unsupported_mode");
}
