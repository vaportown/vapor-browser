const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.trim() : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const samePage = (page, matches) => matches(page.pathname) && Array.isArray(page.references) &&
  page.references.length > 0 && page.references.every(matches);

const stamp = value => typeof value === "string" &&
  /^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])T(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-]\d\d:?\d\d)$/.test(value);

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom" || page?.origin !== origin) return fail("Use the requested Instagram page.");
  const { shortcode } = params;
  if (typeof shortcode !== "string" || !/^[\w-]{1,32}$/.test(shortcode)) return fail("Enter the shortcode from the Instagram link.");
  const kind = params.kind ?? "post";
  if (!["post", "reel"].includes(kind)) return fail("Choose post or reel.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Instagram to finish loading.");
  const segment = kind === "post" ? "p" : "reel";
  const route = value => clean(value).match(/^\/(?:([\w.]+)\/)?(p|reel)\/([\w-]{1,32})\/?$/);
  const matches = value => {
    const link = route(value);
    return link && link[2] === segment && link[3] === shortcode;
  };
  if (!samePage(page, matches) || !Array.isArray(page.posts)) return fail("Open the requested Instagram post or reel.");
  const posts = page.posts.filter(row => matches(row?.path));
  const row = posts.length === 1 ? posts[0] : null;
  const author = clean(row?.authorPath).match(/^\/([\w.]+)\/?$/)?.[1]?.toLowerCase();
  if (!username(author) || ![page.pathname, ...page.references, row.path].every(path => {
    const owner = route(path)[1];
    return !owner || owner.toLowerCase() === author;
  })) return fail("Check the Instagram post author and permalink.");
  const text = clean(row.text);
  const altText = clean(row.alt);
  if ((!text && !altText) || !stamp(row.createdAt)) return fail("Wait for Instagram to load this post.");
  return {
    ok: true, inspectedCount: page.posts.length,
    output: {
      availability: "available", post: {
        id: shortcode, shortcode, kind, url: origin + "/" + segment + "/" + shortcode + "/", author,
        text: text || null, createdAt: row.createdAt, metrics: null, media: altText ? { altText } : null
      }
    }
  };
}
