const ORIGIN = "https://www.tiktok.com";
const fail = reason => ({ ok: false, reason });
const text = value => typeof value === "string" ? value.trim() : "";
const digits = value => {
  const s = typeof value === "number" && Number.isSafeInteger(value) && value > 0 ? String(value) : text(value);
  return /^\d{1,24}$/.test(s) ? s : "";
};
const handleOk = value => typeof value === "string" && /^[A-Za-z0-9._]{1,64}$/.test(value);
const count = value => {
  if (typeof value === "number" && Number.isFinite(value) && value >= 0) return Math.round(value);
  if (typeof value === "string" && /^\d{1,18}$/.test(value)) return Number(value);
  return null;
};
const compact = value => {
  if (typeof value !== "string") return null;
  const m = value.trim().replace(/,/g, "").match(/^(\d+(?:\.\d+)?)([KMB])?$/i);
  if (!m) return null;
  const scale = { K: 1e3, M: 1e6, B: 1e9 }[(m[2] || "").toUpperCase()] || 1;
  return Math.round(Number(m[1]) * scale);
};
const iso = value => {
  const n = typeof value === "number" ? value : (typeof value === "string" && /^\d{1,12}$/.test(value) ? Number(value) : NaN);
  if (!Number.isSafeInteger(n) || n <= 0) return null;
  // The sandbox has no Date, so convert Unix seconds to UTC by the civil-from-days rule.
  const days = Math.floor(n / 86400);
  const rest = n - days * 86400;
  const z = days + 719468;
  const era = Math.floor(z / 146097);
  const doe = z - era * 146097;
  const yoe = Math.floor((doe - Math.floor(doe / 1460) + Math.floor(doe / 36524) - Math.floor(doe / 146096)) / 365);
  const doy = doe - (365 * yoe + Math.floor(yoe / 4) - Math.floor(yoe / 100));
  const mp = Math.floor((5 * doy + 2) / 153);
  const day = doy - Math.floor((153 * mp + 2) / 5) + 1;
  const month = mp < 10 ? mp + 3 : mp - 9;
  const year = yoe + era * 400 + (month <= 2 ? 1 : 0);
  const pad = (value, width = 2) => String(value).padStart(width, "0");
  return pad(year, 4) + "-" + pad(month) + "-" + pad(day) + "T" + pad(Math.floor(rest / 3600)) + ":" +
    pad(Math.floor(rest % 3600 / 60)) + ":" + pad(rest % 60) + ".000Z";
};
const clampInt = (value, fallback, min, max) => {
  const n = typeof value === "number" ? value : (typeof value === "string" && value.trim() ? Number(value) : NaN);
  return Number.isFinite(n) ? Math.max(min, Math.min(max, Math.trunc(n))) : fallback;
};
const cleanHandle = value => {
  let s = text(value);
  if (s.startsWith("https://www.tiktok.com/")) s = s.slice(ORIGIN.length);
  s = s.replace(/^\/+/, "").replace(/^@/, "").replace(/[/?#].*$/, "");
  return handleOk(s) ? s : "";
};
const sameHandle = (a, b) => typeof a === "string" && typeof b === "string" && a.toLowerCase() === b.toLowerCase();

function decode(value) {
  try { return decodeURIComponent(value.replace(/\+/g, " ")); } catch (_) { return value; }
}

// Splits a tapped TikTok URL into its path and query. Other origins return null.
function route(url) {
  if (typeof url !== "string" || !url.startsWith(ORIGIN + "/")) return null;
  const rest = url.slice(ORIGIN.length).split("#")[0];
  const q = rest.indexOf("?");
  const path = q < 0 ? rest : rest.slice(0, q);
  const query = {};
  if (q >= 0) {
    for (const part of rest.slice(q + 1).split("&")) {
      if (!part) continue;
      const eq = part.indexOf("=");
      const key = decode(eq < 0 ? part : part.slice(0, eq));
      if (key && !(key in query)) query[key] = decode(eq < 0 ? "" : part.slice(eq + 1));
    }
  }
  return { path, query };
}

// Successful JSON responses from the tap, oldest first.
function exchanges(payload) {
  const out = [];
  for (const entry of Array.isArray(payload) ? payload : []) {
    if (!entry || typeof entry !== "object") continue;
    if (typeof entry.status === "number" && (entry.status < 200 || entry.status >= 300)) continue;
    const where = route(entry.url);
    let body = entry.body;
    if (typeof body === "string") { try { body = JSON.parse(body); } catch (_) { body = null; } }
    if (!where || !body || typeof body !== "object" || Array.isArray(body)) continue;
    out.push({ path: where.path, query: where.query, body });
  }
  return out;
}

// TikTok reports an API error in status_code or statusCode inside HTTP 200.
const apiError = body => {
  const code = typeof body.status_code === "number" ? body.status_code : body.statusCode;
  return typeof code === "number" && code !== 0;
};

function author(raw) {
  if (!raw || typeof raw !== "object" || !handleOk(raw.uniqueId)) return null;
  return {
    id: digits(raw.id) || null,
    handle: raw.uniqueId,
    displayName: text(raw.nickname) || raw.uniqueId,
    secUid: text(raw.secUid) || null,
    verified: raw.verified === true,
    url: ORIGIN + "/@" + raw.uniqueId
  };
}

// One video or photo post in TikTok's web item format.
function item(raw) {
  if (!raw || typeof raw !== "object") return null;
  const id = digits(raw.id);
  const by = author(raw.author);
  if (!id || !by || typeof raw.desc !== "string") return null;
  const v2 = raw.statsV2 && typeof raw.statsV2 === "object" ? raw.statsV2 : {};
  const v1 = raw.stats && typeof raw.stats === "object" ? raw.stats : {};
  const metric = key => count(v2[key]) ?? count(v1[key]);
  const music = raw.music && typeof raw.music === "object" ? raw.music : null;
  const photo = !!(raw.imagePost && Array.isArray(raw.imagePost.images));
  const tags = [];
  for (const tag of Array.isArray(raw.textExtra) ? raw.textExtra : []) {
    const name = tag && text(tag.hashtagName);
    if (name && !tags.includes(name) && tags.length < 30) tags.push(name);
  }
  return {
    id,
    url: ORIGIN + "/@" + by.handle + "/" + (photo ? "photo" : "video") + "/" + id,
    author: by,
    text: raw.desc,
    createdAt: iso(raw.createTime),
    metrics: {
      plays: metric("playCount"), likes: metric("diggCount"), comments: metric("commentCount"),
      shares: metric("shareCount"), saves: metric("collectCount"), reposts: metric("repostCount")
    },
    music: music ? {
      id: digits(music.id) || null, title: text(music.title) || null,
      author: text(music.authorName) || null, original: music.original === true
    } : null,
    media: {
      type: photo ? "photo" : "video",
      durationSec: photo ? null : count(raw.video && raw.video.duration),
      imageCount: photo ? raw.imagePost.images.length : null
    },
    hashtags: tags,
    isAd: raw.isAd === true,
    isPinned: raw.isPinnedItem === true
  };
}

// Reads one list of items. Any row in an unknown format fails the read.
function items(list, seen, out) {
  for (const raw of list) {
    const post = item(raw);
    if (!post) return false;
    if (seen.has(post.id)) continue;
    seen.add(post.id);
    out.push(post);
  }
  return true;
}

// A card the page drew: a link to the post and what the card shows.
function card(raw) {
  if (!raw || typeof raw !== "object") return null;
  const link = text(raw.path).match(/^\/@([A-Za-z0-9._]{1,64})\/(video|photo)\/(\d{1,24})\/?$/);
  if (!link || typeof raw.text !== "string") return null;
  const handle = link[1];
  return {
    id: link[3],
    url: ORIGIN + "/@" + handle + "/" + link[2] + "/" + link[3],
    author: {
      id: null, handle, displayName: text(raw.authorName) || handle, secUid: null, verified: false,
      url: ORIGIN + "/@" + handle
    },
    text: raw.text.trim(),
    createdAt: null,
    metrics: { plays: compact(raw.views), likes: null, comments: null, shares: null, saves: null, reposts: null },
    music: null,
    media: { type: link[2], durationSec: null, imageCount: null },
    hashtags: [],
    isAd: false,
    isPinned: false
  };
}

function cards(list, seen, out) {
  for (const raw of list) {
    const post = card(raw);
    if (!post) return false;
    if (seen.has(post.id)) continue;
    seen.add(post.id);
    out.push(post);
  }
  return true;
}

// TikTok returns statusCode 10202 for an unknown username and 10221 for a banned one.
const UNAVAILABLE = [10202, 10221, 10223];

function header(user, stats, bio) {
  const by = author(user);
  if (!by || !stats || typeof stats !== "object") return null;
  return {
    ...by,
    bio: typeof bio === "string" ? bio : null,
    private: user.privateAccount === true,
    metrics: {
      followers: count(stats.followerCount), following: count(stats.followingCount),
      likes: count(stats.heartCount ?? stats.heart), videos: count(stats.videoCount), friends: count(stats.friendCount)
    }
  };
}

export function transform({ mode, params = {}, payload } = {}) {
  const handle = cleanHandle(params.handle);
  if (!handle) return fail("Enter a TikTok username without @.");
  const maxItems = clampInt(params.maxItems, 12, 1, 30);

  if (mode === "project_network") {
    let matched = 0;
    let inspected = 0;
    let hasMore = null;
    let cursor = null;
    let profile = null;
    const seen = new Set();
    const out = [];
    for (const ex of exchanges(payload)) {
      if (ex.path !== "/api/post/item_list/") continue;
      const body = ex.body;
      if (apiError(body)) return fail("TikTok refused the profile video request.");
      if (!Array.isArray(body.itemList)) {
        if (body.itemList === undefined) continue;
        return fail("TikTok sent the profile videos in an unknown format.");
      }
      const list = body.itemList;
      if (!list.length) continue;
      const first = list[0] && list[0].author;
      if (!first || !sameHandle(first.uniqueId, handle)) {
        if (first && handleOk(first.uniqueId)) continue;
        return fail("TikTok sent a profile video in an unknown format.");
      }
      const start = out.length;
      if (!items(list, seen, out)) return fail("TikTok sent a profile video in an unknown format.");
      if (out.slice(start).some(post => !sameHandle(post.author.handle, handle))) {
        return fail("The TikTok video list mixes accounts.");
      }
      matched += 1;
      inspected += list.length;
      profile = profile || header(first, list[0].authorStatsV2 || list[0].authorStats, first.signature);
      if (typeof body.hasMore === "boolean") hasMore = body.hasMore;
      if (typeof body.cursor === "string" || typeof body.cursor === "number") cursor = String(body.cursor);
    }
    if (!matched || !profile) return fail("Missing the TikTok video list for @" + handle + ".");
    return {
      ok: true, inspectedCount: inspected,
      output: {
        availability: "available", profile, videosLoaded: true,
        count: Math.min(out.length, maxItems), hasMore, cursor, videos: out.slice(0, maxItems)
      }
    };
  }

  if (mode === "project_dom") {
    const page = payload;
    if (!page || page.origin !== ORIGIN) return fail("Use the TikTok page.");
    const path = text(page.pathname).match(/^\/@([A-Za-z0-9._]{1,64})\/?$/);
    if (!path || !sameHandle(path[1], handle)) return fail("Open the requested TikTok profile.");
    if (typeof page.statusCode === "number" && UNAVAILABLE.includes(page.statusCode)) {
      return { ok: true, inspectedCount: 0, output: { availability: "unavailable" } };
    }
    if (page.statusCode !== 0 || !page.user) return fail("Wait for TikTok to load this profile.");
    const profile = header(page.user, page.stats, page.user.signature);
    if (!profile) return fail("TikTok described this profile in an unknown format.");
    if (!sameHandle(profile.handle, handle)) return fail("The page describes a different TikTok account.");
    if (!Array.isArray(page.posts)) return fail("Wait for TikTok to load this profile.");
    const seen = new Set();
    const out = [];
    if (!cards(page.posts, seen, out)) return fail("TikTok drew a profile video in an unknown format.");
    if (out.some(post => !sameHandle(post.author.handle, handle))) return fail("The TikTok video grid mixes accounts.");
    const videosLoaded = out.length > 0 || page.gridEmpty === true || profile.private || profile.metrics.videos === 0;
    return {
      ok: true, inspectedCount: 1 + page.posts.length,
      output: {
        availability: "available", profile, videosLoaded,
        count: Math.min(out.length, maxItems), hasMore: null, cursor: null, videos: out.slice(0, maxItems)
      }
    };
  }
  return fail("Unsupported transform mode for tiktok.profile.read@1.");
}
