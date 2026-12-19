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

// TikTok returns statusCode 10204 for a removed or missing video and 10216 or 10222 for a private one.
const UNAVAILABLE = [10201, 10204, 10215, 10216, 10222];

function comment(raw) {
  if (!raw || typeof raw !== "object") return null;
  const handle = cleanHandle(raw.authorPath);
  if (!handle || typeof raw.text !== "string") return null;
  const replies = text(raw.replies).match(/(\d[\d,.]*[KMB]?)/i);
  return {
    id: null,
    author: { handle, displayName: text(raw.authorName) || handle, url: ORIGIN + "/@" + handle },
    text: raw.text.trim(),
    createdText: text(raw.time) || null,
    likes: compact(text(raw.likes) || "0"),
    replyCount: replies ? compact(replies[1]) : 0,
    pinned: raw.pinned === true,
    byCreator: raw.byCreator === true
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  if (mode !== "project_dom") return fail("Unsupported transform mode for tiktok.post.read@1.");
  const videoId = digits(params.videoId);
  if (!videoId) return fail("Enter the numeric TikTok video ID from the link.");
  const wanted = params.handle === undefined || params.handle === null || params.handle === "" ? "" : cleanHandle(params.handle);
  if (params.handle && !wanted) return fail("Enter a TikTok username without @.");
  const maxComments = clampInt(params.maxComments, 20, 0, 50);
  if (!page || page.origin !== ORIGIN) return fail("Use the TikTok page.");
  const path = text(page.pathname).match(/^\/@([A-Za-z0-9._]{0,64})\/(?:video|photo)\/(\d{1,24})\/?$/);
  if (!path || path[2] !== videoId) return fail("Open the requested TikTok video.");
  if (typeof page.statusCode === "number" && UNAVAILABLE.includes(page.statusCode)) {
    return { ok: true, inspectedCount: 0, output: { availability: "unavailable" } };
  }
  if (page.statusCode !== 0) return fail("Wait for TikTok to load this video.");
  const post = item(page.item);
  if (!post) return fail("TikTok described this video in an unknown format.");
  if (post.id !== videoId) return fail("The page describes a different TikTok video.");
  if ((path[1] && !sameHandle(path[1], post.author.handle)) || (wanted && !sameHandle(wanted, post.author.handle))) {
    return fail("The TikTok video belongs to a different account.");
  }
  if (!Array.isArray(page.comments)) return fail("Wait for the TikTok comments to load.");
  const comments = [];
  for (const raw of page.comments) {
    const row = comment(raw);
    if (!row) return fail("TikTok drew a comment in an unknown format.");
    comments.push(row);
  }
  return {
    ok: true, inspectedCount: 1 + page.comments.length,
    output: {
      availability: "available",
      post,
      commentsShown: page.commentsShown === true,
      comments: comments.slice(0, maxComments)
    }
  };
}
