const origin = "https://www.threads.com";
const fail = reason => ({ ok: false, reason });
const username = value => typeof value === "string" && /^[a-z0-9_.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";

function target(params) {
  const handle = typeof params.handle === "string" ? params.handle.trim() : "";
  const action = typeof params.action === "string" ? params.action.trim().toLowerCase() : "";
  if (!username(handle)) return { error: "Enter a lowercase Threads username without @." };
  if (action !== "follow" && action !== "unfollow") return { error: "Choose follow or unfollow." };
  return { handle, action };
}

function preflight(params, dom) {
  const goal = target(params);
  if (goal.error) return fail(goal.error);
  if (dom.signIn === true) return fail("Sign in to Threads in this profile before following.");
  if (dom.unavailable === true) return fail("Threads shows this profile as unavailable.");
  if (dom.dialog === true) return fail("Close the open Threads dialog before following.");
  const path = "/@" + goal.handle;
  const same = value => clean(value).replace(/\/$/, "") === path;
  const refs = Array.isArray(dom.references) ? dom.references : [];
  if (!same(dom.pathname) || !refs.every(same) || dom.profileHandle !== goal.handle) {
    return fail("Active Threads tab is not the profile of @" + goal.handle + ".");
  }
  const viewer = typeof dom.viewerHandle === "string" ? dom.viewerHandle.toLowerCase() : "";
  if (!username(viewer)) return fail("Threads did not show which account is signed in.");
  const labels = Array.isArray(dom.headerButtons) ? dom.headerButtons : [];
  if (viewer === goal.handle || labels.includes("Edit profile")) return fail("You cannot " + goal.action + " your own Threads profile.");
  if (labels.length !== 1) return fail("Threads did not show one follow button on @" + goal.handle + "'s profile.");
  const label = labels[0];
  if (goal.action === "follow") {
    if (label === "Following") return fail("Already following @" + goal.handle + " on Threads.");
    if (label === "Requested") return fail("A follow request to @" + goal.handle + " is already pending.");
    if (label !== "Follow" && label !== "Follow back") return fail("Threads did not show a Follow button on @" + goal.handle + "'s profile.");
  } else if (label !== "Following") {
    return fail("Not following @" + goal.handle + " on Threads.");
  }
  const name = clean(dom.profileName);
  const who = name ? name + " (@" + goal.handle + ")" : "@" + goal.handle;
  return {
    ok: true,
    resolved: { viewerHandle: viewer, followLabel: goal.action === "follow" ? label : "" },
    summaryDetail: (goal.action === "follow" ? "Follow " : "Unfollow ") + who + " on Threads as @" + viewer
  };
}

function readback(params, dom) {
  const goal = target(params);
  if (goal.error) return { status: "unknown", output: null, reason: goal.error };
  if (clean(dom.pathname).replace(/\/$/, "") !== "/@" + goal.handle) {
    return { status: "unknown", output: null, reason: "Active Threads tab left the profile before readback completed." };
  }
  const labels = Array.isArray(dom.headerButtons) ? dom.headerButtons : null;
  if (!labels || labels.length !== 1) return { status: "unknown", output: null, reason: "The profile's follow button was not readable after the click." };
  const error = clean(dom.errorText);
  if (error) return { status: "unknown", output: null, reason: "Threads showed an error: " + error };
  if (dom.dialog === true) return { status: "unknown", output: null, reason: "A Threads dialog is still open. Check the profile." };
  const label = labels[0];
  const url = origin + "/@" + goal.handle;
  if (goal.action === "follow") {
    if (label === "Following" || label === "Requested") {
      return { status: "applied", output: { handle: goal.handle, action: "follow", following: label === "Following", requested: label === "Requested", url } };
    }
    if (label === "Follow" || label === "Follow back") return { status: "absent", output: null, reason: "The profile still shows " + label + " after the click." };
  } else {
    if (label === "Follow" || label === "Follow back") {
      return { status: "applied", output: { handle: goal.handle, action: "unfollow", following: false, requested: false, url } };
    }
    if (label === "Following") return { status: "absent", output: null, reason: "The profile still shows Following after the click." };
  }
  return { status: "unknown", output: null, reason: "Threads showed " + label + " after the " + goal.action + "." };
}

export function transform({ mode, params = {}, payload } = {}) {
  if (mode === "verify_preflight") {
    if (payload?.origin !== undefined && payload.origin !== origin) return fail("Use Threads to follow this profile.");
    return preflight(params, payload?.dom ?? {});
  }
  if (mode === "verify_readback") return readback(params, payload?.domReadback ?? payload?.dom ?? payload ?? {});
  return fail("unsupported_mode");
}
