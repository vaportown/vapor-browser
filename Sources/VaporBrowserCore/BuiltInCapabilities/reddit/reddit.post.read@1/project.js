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
function bounded(comments) {
  let room = 224 * 1024;
  for (const [commentCount, item] of comments.entries()) {
    const json = JSON.stringify(item);
    room -= json.length + 1;
    if (room >= 0) {
      for (const run of json.match(/[^\x00-\x7f]+/g) || []) room -= 2 * run.length;
    }
    if (room < 0) return { commentCount, comments: comments.slice(0, commentCount), truncated: true };
  }
  return { commentCount: comments.length, comments };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const { subreddit, postId, maxComments = 40 } = params;
  const path = clean(page?.pathname).match(/^\/r\/(\w+)\/comments\/([a-z0-9]+)(?:\/[\w-]*)?\/?$/i);
  const post = readPost(page?.post);
  if (mode !== "project_dom" || page?.origin !== origin || page.signedOut !== false || !post || !path ||
      path[1].toLowerCase() !== clean(subreddit).toLowerCase() || path[2] !== postId ||
      post.subreddit.toLowerCase() !== path[1].toLowerCase() || post.postId !== postId) {
    return failure("Open the requested Reddit post in the signed-in profile.");
  }
  if (!Array.isArray(page.comments)) return failure("Wait for Reddit to load the thread.");
  const comments = [];
  const seen = new Set();
  for (const raw of page.comments) {
    if (raw?.postId !== post.id || seen.has(raw.id)) continue;
    const link = clean(raw.permalink).match(/^\/r\/(\w+)\/comments\/([a-z0-9]+)\/[\w-]+\/([a-z0-9]+)\/?$/i);
    if (!link || link[1].toLowerCase() !== path[1].toLowerCase() ||
        link[2] !== postId || raw.id !== "t1_" + link[3]) continue;
    seen.add(raw.id);
    comments.push({
      id: raw.id, author: clean(raw.author), text: clean(raw.text), score: metric(raw.score),
      depth: metric(raw.depth), createdAt: clean(raw.createdAt) || null, url: origin + raw.permalink
    });
    if (comments.length >= Math.min(200, Math.max(1, maxComments))) break;
  }
  if (page.comments.length && !comments.length) return failure("Reddit returned comments for a different thread.");
  return { ok: true, inspectedCount: 1 + page.comments.length, output: { post, ...bounded(comments) } };
}
