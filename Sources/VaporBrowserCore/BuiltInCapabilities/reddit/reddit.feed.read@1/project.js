const origin = "https://www.reddit.com";
const clean = s => typeof s === "string" ? s.trim() : "";
const failure = reason => ({ ok: false, reason });
const metric = raw => {
  const value = typeof raw === "number" ? raw : /^-?\d+(?:\.\d+)?$/.test(raw) ? Number(raw) : NaN;
  return Number.isFinite(value) && Math.abs(value) <= Number.MAX_SAFE_INTEGER ? value : null;
};

function readPost(raw) {
  const link = clean(raw?.permalink).match(/^\/r\/([\w-]+)\/comments\/([a-z0-9]+)(?:\/[\w-]*)?\/?$/i);
  if (!link || raw.id !== "t3_" + link[2] || !clean(raw.title) ||
      link[1].toLowerCase() !== clean(raw.subreddit).toLowerCase()) return null;
  const ratio = metric(raw.upvoteRatio);
  return {
    id: raw.id, postId: link[2], url: origin + raw.permalink, subreddit: raw.subreddit,
    title: clean(raw.title), text: clean(raw.body), author: clean(raw.author),
    authorId: clean(raw.authorId) || null, createdAt: clean(raw.createdAt) || null,
    postType: clean(raw.postType) || null, media: null,
    metrics: {
      score: metric(raw.score), comments: metric(raw.commentCount),
      upvoteRatio: ratio !== null && ratio >= 0 && ratio <= 1 ? ratio : null
    }
  };
}

// Reserve space for the envelope and metadata. Each non-ASCII code unit uses at most three UTF-8 bytes.
function bounded(items) {
  let room = 224 * 1024;
  for (const [count, item] of items.entries()) {
    const json = JSON.stringify(item);
    room -= json.length + 1;
    if (room >= 0) {
      for (const run of json.match(/[^\x00-\x7f]+/g) || []) room -= 2 * run.length;
    }
    if (room < 0) return { count, items: items.slice(0, count), truncated: true };
  }
  return { count: items.length, items };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const { subreddit, sort, maxItems = 20 } = params;
  if (subreddit !== undefined && !/^\w{2,32}$/.test(clean(subreddit))) {
    return failure("Enter a subreddit name without r/.");
  }
  if (sort !== undefined && !["best", "hot", "new", "top", "rising"].includes(sort)) {
    return failure("Choose best, hot, new, top, or rising.");
  }
  const path = (subreddit ? "/r/" + subreddit : "") + (sort ? "/" + sort : "");
  if (mode !== "project_dom" || page?.origin !== origin || page.signedOut !== false ||
      clean(page.pathname).replace(/\/$/, "").toLowerCase() !== path.toLowerCase()) {
    return failure("Open the requested Reddit feed in the signed-in profile.");
  }
  if (!Array.isArray(page.posts) || (page.posts.length === 0 && page.empty !== true)) {
    return failure("Wait for Reddit to load the feed.");
  }
  const info = page.subredditInfo;
  if (info && (!subreddit || clean(info.name).toLowerCase() !== subreddit.toLowerCase())) {
    return failure("The subreddit header differs from the requested feed.");
  }
  const seen = new Set();
  const items = [];
  for (const row of page.posts) {
    const post = readPost(row);
    if (!post || seen.has(post.id)) continue;
    if (subreddit && post.subreddit.toLowerCase() !== subreddit.toLowerCase()) continue;
    seen.add(post.id);
    items.push(post);
    if (items.length >= Math.min(100, Math.max(1, maxItems))) break;
  }
  if (page.posts.length && !items.length) return failure("Reddit returned no matching posts.");
  return {
    ok: true, inspectedCount: page.posts.length,
    output: {
      feedKind: subreddit ? "subreddit" : "home", subreddit: subreddit || null, sort: sort || null,
      subredditInfo: info ? {
        name: info.name, displayName: clean(info.displayName), description: clean(info.description),
        subredditId: clean(info.subredditId) || null, weeklyActiveUsers: metric(info.weeklyActiveUsers),
        weeklyContributions: metric(info.weeklyContributions)
      } : null,
      ...bounded(items)
    }
  };
}
