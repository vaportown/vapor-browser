const origin = "https://news.ycombinator.com";
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const failure = reason => ({ ok: false, reason });
const refusals = { rate_limited: true, expired_form: true };

export function transform({ mode, params = {}, payload } = {}) {
  const { title, url, text } = params;
  const link = url === undefined || url === "" ? null : url;
  const body = text === undefined || text === "" ? null : text;
  if (typeof title !== "string" || !clean(title) || title !== clean(title) || title.length > 80 ||
      (link !== null && (typeof link !== "string" || link.length > 2048 || !/^https?:\/\/[^\s/?#]+[^\s]*$/i.test(link))) ||
      (body !== null && (typeof body !== "string" || !body.trim() || body.length > 10000)) || (link === null && body === null)) {
    return failure("Enter a title up to 80 characters and an http or https URL, text up to 10,000 characters, or both.");
  }
  if (mode === "verify_preflight") {
    const page = payload?.dom;
    if (page?.notice === "blocked") return failure("Hacker News is limiting requests. Wait a minute, then try again.");
    if (payload?.origin !== origin || page?.origin !== origin || page.pathname !== "/lists" || page.op !== "lists") {
      return failure("Open Hacker News in the signed-in profile.");
    }
    if (page.signedOut !== false || !/^[\w-]{2,15}$/.test(clean(page.viewerName)) ||
        payload.viewerHandle !== "@" + page.viewerName) {
      return failure("Sign in to Hacker News in this profile and retry.");
    }
    if (page.submitStatus !== 200 || page.form !== "ready") {
      return failure("Hacker News shows no submit form for this session. It may limit new submissions.");
    }
    if (page.submittedStatus !== 200 || page.duplicate !== false) {
      return failure("Your recent submissions include a story with this title and link, or could not be read. Check them before retrying.");
    }
    return {
      ok: true,
      resolved: { viewerName: page.viewerName },
      summaryDetail: "Submit “" + title + "” to Hacker News as " + page.viewerName +
        (link ? " linking " + link.slice(0, 120) : " as a text post")
    };
  }
  if (mode === "verify_readback") {
    const page = payload?.domReadback;
    if (page?.origin !== origin || page.pending !== false) return { status: "unknown", output: null };
    const matches = Array.isArray(page.matches) ? page.matches : [];
    const listed = page.listStatus === 200 && page.op === "submitted" && page.viewerMatches === true;
    if (listed && matches.length === 1 && matches[0]?.fresh === true && /^\d{1,12}$/.test(clean(matches[0].id))) {
      const id = matches[0].id;
      return { status: "applied", output: { id, url: origin + "/item?id=" + id, title, link: link ?? origin + "/item?id=" + id } };
    }
    if (refusals[page.notice] === true && (!listed || matches.length === 0)) {
      return { status: "absent", output: { reason: page.notice } };
    }
    // HN sends a link submitted recently to the existing story instead of creating one.
    const shown = page.shownStory;
    if (link && listed && matches.length === 0 && page.pathname === "/item" && /^\d{1,12}$/.test(clean(shown?.id)) &&
        (shown.author !== page.viewer || shown.fresh !== true)) {
      return { status: "absent", output: { reason: "duplicate", existingId: shown.id, url: origin + "/item?id=" + shown.id } };
    }
    return { status: "unknown", output: page.notice ? { reason: page.notice } : null };
  }
  return failure("Unsupported Hacker News submit operation.");
}
