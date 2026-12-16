const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const samePage = (page, matches) => matches(page.pathname) && Array.isArray(page.references) &&
  page.references.length > 0 && page.references.every(matches);

function verifiedProfile(page, handle) {
  const title = clean(page.title).match(/^(.*?)\s*\(@([\w.]+)\)/);
  if (page.type !== "profile" || !title || title[2].toLowerCase() !== handle || !Array.isArray(page.names)) return null;
  const displayName = clean(title[1]);
  const matches = page.names.some(name => clean(name).replace(/^@/, "").toLowerCase() === handle ||
    (displayName && clean(name) === displayName));
  return matches ? { displayName: displayName || null } : null;
}

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom" || page?.origin !== origin) return fail("Use the requested Instagram page.");
  if (!username(params.handle)) return fail("Enter an Instagram username without @.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Instagram to finish loading.");
  const handle = params.handle.toLowerCase();
  const path = "/" + handle;
  const matches = value => clean(value).replace(/\/$/, "").toLowerCase() === path;
  const identity = verifiedProfile(page, handle);
  if (!samePage(page, matches) || !identity) return fail("Open the requested Instagram profile.");
  return {
    ok: true, inspectedCount: 1, output: {
      availability: "available", handle, url: origin + path + "/",
      displayName: identity.displayName, description: clean(page.description) || null
    }
  };
}
