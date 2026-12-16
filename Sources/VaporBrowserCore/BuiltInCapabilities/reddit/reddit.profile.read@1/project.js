const origin = "https://www.reddit.com";
const clean = value => typeof value === "string" ? value.trim() : "";
const count = value => Number.isSafeInteger(value) ? value : null;
const failure = reason => ({ ok: false, reason });

export function transform({ mode, params = {}, payload } = {}) {
  const handle = clean(params.handle);
  if (!/^[\w-]{2,40}$/.test(handle)) return failure("Enter a Reddit username without u/.");
  const path = "/user/" + handle + "/";
  const endpoint = path + "about.json?raw_json=1";
  const url = origin + path;
  if (mode === "build_fetch" && payload?.origin === origin && /^@t2_[a-z0-9]+$/i.test(clean(payload.handle)) &&
      payload.subject === payload.handle.toLowerCase()) {
    return { ok: true, method: "GET", path: endpoint, headers: { accept: "application/json" } };
  }
  if (mode === "project_network" && Array.isArray(payload) && payload.length === 1) {
    const row = payload[0];
    const profile = row?.body?.data;
    if (row?.url === origin + endpoint && row.method === "GET" && row.status === 200 && row.body?.kind === "t2" &&
        /^[a-z0-9]+$/i.test(clean(profile?.id)) && clean(profile?.name).toLowerCase() === handle.toLowerCase()) {
      return {
        ok: true, inspectedCount: 1, output: {
          id: "t2_" + profile.id, handle: profile.name, url,
          displayName: clean(profile.subreddit?.title).slice(0, 600) || profile.name,
          description: clean(profile.subreddit?.public_description).slice(0, 2000),
          totalKarma: count(profile.total_karma), postKarma: count(profile.link_karma),
          commentKarma: count(profile.comment_karma), createdUtc: count(profile.created_utc)
        }
      };
    }
  }
  if (mode === "project_dom" && payload?.origin === origin && payload.signedOut === false &&
      clean(payload.pathname).replace(/\/?$/, "/").toLowerCase() === path.toLowerCase() &&
      clean(payload.heading).replace(/^u\//i, "").toLowerCase() === handle.toLowerCase()) {
    const karma = clean(payload.karma).replaceAll(",", "");
    return {
      ok: true, inspectedCount: 1, output: {
        id: null, handle, url, displayName: handle, description: null,
        totalKarma: /^-?\d+$/.test(karma) ? count(Number(karma)) : null,
        postKarma: null, commentKarma: null, createdUtc: null
      }
    };
  }
  return failure("Open the requested Reddit profile and retry.");
}
