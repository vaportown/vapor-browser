const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const actions = { like: ["liked", true], unlike: ["liked", false], save: ["saved", true], unsave: ["saved", false] };
const verbs = { like: "Like", unlike: "Unlike", save: "Save", unsave: "Unsave" };
const route = value => clean(value).match(/^\/(?:([\w.]+)\/)?(p|reel)\/([\w-]{1,32})\/?$/);

function goal(params) {
  const shortcode = typeof params.shortcode === "string" ? params.shortcode.trim() : "";
  const action = typeof params.action === "string" ? params.action.trim().toLowerCase() : "";
  if (!/^[\w-]{1,32}$/.test(shortcode)) return { error: "Enter the shortcode from the Instagram post link." };
  if (!actions[action]) return { error: "Choose like, unlike, save, or unsave." };
  return { shortcode, action };
}

// The address and every page reference must name the post. Any owner they name must agree.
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
  const { shortcode, action } = want;
  if (dom.signIn === true) return fail("Sign in to Instagram in this profile first.");
  if (dom.unavailable === true) return fail("Instagram shows this post as unavailable.");
  if (dom.dialog === true) return fail("Close the open Instagram dialog first.");
  const author = postOwner(dom, shortcode);
  if (author === null) return fail("Active Instagram tab is not post " + shortcode + ".");
  if (!author) return fail("Instagram did not show one author for post " + shortcode + ".");
  const viewers = Array.isArray(dom.viewers) ? dom.viewers.filter(username) : [];
  if (viewers.length !== 1) return fail("Instagram did not show which account is signed in.");
  if (dom.bars !== 1) return fail("Instagram did not show one action row for post " + shortcode + ".");
  const [field, wanted] = actions[action];
  const current = dom[field];
  const noun = field === "liked" ? "liked" : "saved";
  if (current !== true && current !== false) return fail("Instagram did not show whether post " + shortcode + " is " + noun + ".");
  if (current === wanted) return fail("Post " + shortcode + " is " + (wanted ? "already " : "not ") + noun + ".");
  if ((field === "liked" ? dom.likeEnabled : dom.saveEnabled) !== true) return fail("The " + (field === "liked" ? "like" : "save") + " control is unavailable on post " + shortcode + ".");
  return {
    ok: true, resolved: { author, viewerHandle: viewers[0] },
    summaryDetail: verbs[action] + " @" + author + "'s Instagram post " + shortcode + " as @" + viewers[0]
  };
}

function readback(params, dom) {
  const want = goal(params);
  if (want.error) return { status: "unknown", output: null, reason: want.error };
  const { shortcode, action } = want;
  const refs = Array.isArray(dom.references) ? dom.references : [];
  if ([dom.pathname, ...refs].some(value => route(value)?.[3] !== shortcode)) {
    return { status: "unknown", output: null, reason: "Active Instagram tab left post " + shortcode + " before readback completed." };
  }
  if (dom.bars !== 1) return { status: "unknown", output: null, reason: "Instagram did not show one action row for post " + shortcode + "." };
  const [field, wanted] = actions[action];
  const applied = dom[field] === wanted;
  const error = clean(dom.errorText);
  if (error) {
    return { status: "unknown", output: null, reason: applied
      ? "Instagram showed an error and the new state together: " + error : "Instagram showed an error: " + error };
  }
  if (!applied) return { status: "unknown", output: null, reason: "Instagram did not show post " + shortcode + " as " + action + "d." };
  return {
    status: "applied",
    output: {
      shortcode, action, liked: dom.liked === true ? true : dom.liked === false ? false : null,
      saved: dom.saved === true ? true : dom.saved === false ? false : null, url: origin + "/p/" + shortcode + "/"
    }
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
