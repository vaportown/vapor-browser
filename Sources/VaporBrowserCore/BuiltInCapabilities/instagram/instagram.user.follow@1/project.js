const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const count = value => Number.isSafeInteger(value) && value >= 0 ? value : -1;

function goal(params) {
  const handle = typeof params.handle === "string" ? params.handle.trim().replace(/^@/, "") : "";
  const action = typeof params.action === "string" ? params.action.trim().toLowerCase() : "";
  if (!username(handle)) return { error: "Enter an Instagram username without @." };
  if (action !== "follow" && action !== "unfollow") return { error: "Choose follow or unfollow." };
  return { handle: handle.toLowerCase(), action };
}

function onProfile(dom, handle) {
  const shown = Array.isArray(dom.headerHandles) ? dom.headerHandles : [];
  return clean(dom.pathname).replace(/\/$/, "").toLowerCase() === "/" + handle && dom.profileHandle === handle && shown.includes(handle);
}

function preflight(params, dom) {
  const want = goal(params);
  if (want.error) return fail(want.error);
  const { handle, action } = want;
  if (dom.signIn === true) return fail("Sign in to Instagram in this profile first.");
  if (dom.unavailable === true) return fail("Instagram shows this profile as unavailable.");
  if (dom.dialog === true) return fail("Close the open Instagram dialog first.");
  if (!onProfile(dom, handle)) return fail("Active Instagram tab is not the profile of @" + handle + ".");
  const viewers = Array.isArray(dom.viewers) ? dom.viewers.filter(username) : [];
  if (viewers.length !== 1) return fail("Instagram did not show which account is signed in.");
  if (viewers[0] === handle || count(dom.editProfile) > 0) return fail("Cannot " + action + " your own Instagram profile.");
  const [follow, back, following, requested] = [dom.follow, dom.followBack, dom.following, dom.requested].map(count);
  if ([follow, back, following, requested].includes(-1) || follow + back + following + requested !== 1) {
    return fail("Instagram did not show one follow button on @" + handle + "'s profile.");
  }
  const name = clean(dom.profileName);
  const who = name ? name + " (@" + handle + ")" : "@" + handle;
  const resolved = { viewerHandle: viewers[0] };
  if (action === "follow") {
    if (following) return fail("Already following @" + handle + " on Instagram.");
    if (requested) return fail("A follow request to @" + handle + " is already pending.");
    resolved.followLabel = follow ? "Follow" : "Follow Back";
  } else {
    if (requested) return fail("Instagram shows a pending request to @" + handle + ". Cancel it in Instagram.");
    if (!following) return fail("Not following @" + handle + " on Instagram.");
  }
  return { ok: true, resolved, summaryDetail: (action === "follow" ? "Follow " : "Unfollow ") + who + " on Instagram as @" + viewers[0] };
}

function readback(params, dom) {
  const want = goal(params);
  if (want.error) return { status: "unknown", output: null, reason: want.error };
  const { handle, action } = want;
  if (!onProfile(dom, handle)) return { status: "unknown", output: null, reason: "Active Instagram tab left @" + handle + "'s profile before readback completed." };
  const [follow, back, following, requested] = [dom.follow, dom.followBack, dom.following, dom.requested].map(count);
  if ([follow, back, following, requested].includes(-1) || follow + back + following + requested !== 1) {
    return { status: "unknown", output: null, reason: "Instagram did not show one follow button on @" + handle + "'s profile." };
  }
  const applied = action === "follow" ? following + requested === 1 : follow + back === 1;
  const error = clean(dom.errorText);
  if (error) {
    return { status: "unknown", output: null, reason: applied
      ? "Instagram showed an error and the new state together: " + error : "Instagram showed an error: " + error };
  }
  if (!applied) return { status: "unknown", output: null, reason: "Instagram did not show @" + handle + " as " + action + "ed." };
  return {
    status: "applied",
    output: { handle, action, following: following === 1, requested: requested === 1, url: origin + "/" + handle + "/" }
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
