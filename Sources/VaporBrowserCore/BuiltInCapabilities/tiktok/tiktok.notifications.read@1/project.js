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

// Notice groups confirmed in the web app. Other tabs read the drawn list.
const GROUPS = { followers: 7 };
const TABS = ["all", "likes", "comments", "mentions", "followers"];
// A filtered tab can still show the All list for a moment after the click. Each row must be of the tab's kind.
const KINDS = { likes: "like", comments: "comment", mentions: "mention", followers: "follow" };

function follower(raw) {
  if (!raw || typeof raw !== "object") return null;
  const id = digits(raw.nid_str) || digits(raw.nid);
  const from = raw.follow && raw.follow.from_user;
  if (!id || !from || !handleOk(from.unique_id)) return null;
  return {
    id,
    kind: "follow",
    actor: { id: digits(from.uid) || null, handle: from.unique_id, displayName: text(from.nickname) || from.unique_id, url: ORIGIN + "/@" + from.unique_id },
    text: "started following you.",
    createdAt: iso(raw.create_time),
    createdText: null,
    isRead: raw.has_read === true,
    postUrl: null
  };
}

function row(raw) {
  const handle = raw && cleanHandle(raw.actorPath);
  if (!handle || typeof raw.content !== "string") return null;
  const content = raw.content.replace(/\s+/g, " ").trim();
  const split = content.match(/^(.*?)\s*·\s*([^·]{1,24})$/);
  const body = split ? split[1] : content;
  const post = text(raw.postPath).match(/^\/@([A-Za-z0-9._]{1,64})\/(video|photo)\/(\d{1,24})\/?$/);
  const kind = /started following you/i.test(body) ? "follow"
    : /liked your/i.test(body) ? "like"
    : /mentioned you|tagged you/i.test(body) ? "mention"
    : /commented|replied/i.test(body) ? "comment" : "other";
  return {
    id: null,
    kind,
    actor: { id: null, handle, displayName: text(raw.actorName) || handle, url: ORIGIN + "/@" + handle },
    text: body,
    createdAt: null,
    createdText: split ? split[2].trim() : null,
    isRead: null,
    postUrl: post ? ORIGIN + post[0].replace(/\/$/, "") : null
  };
}

export function transform({ mode, params = {}, payload } = {}) {
  const tab = text(params.tab || "all").toLowerCase();
  if (!TABS.includes(tab)) return fail("Choose all, likes, comments, mentions, or followers.");
  const maxItems = clampInt(params.maxItems, 20, 1, 50);
  const result = (list, inspected, hasMore) => ({
    ok: true, inspectedCount: inspected,
    output: { availability: "available", tab, count: Math.min(list.length, maxItems), hasMore, items: list.slice(0, maxItems) }
  });

  if (mode === "project_network") {
    const group = GROUPS[tab];
    if (!group) return fail("Read the " + tab + " tab from the page.");
    let matched = 0;
    let inspected = 0;
    let hasMore = null;
    const seen = new Set();
    const out = [];
    for (const ex of exchanges(payload)) {
      if (ex.path !== "/api/notice/multi/") continue;
      let asked = null;
      try { asked = JSON.parse(ex.query.group_list || "null"); } catch (_) { asked = null; }
      if (!Array.isArray(asked) || asked.length !== 1 || !asked[0] || asked[0].group !== group) continue;
      const body = ex.body;
      if (apiError(body)) return fail("TikTok refused the notifications request.");
      if (!Array.isArray(body.notice_lists)) return fail("TikTok sent notifications in an unknown format.");
      for (const list of body.notice_lists) {
        if (!list || list.group !== group) return fail("TikTok answered with a different notification group.");
        const rows = list.notice_list || [];
        if (!Array.isArray(rows)) return fail("TikTok sent notifications in an unknown format.");
        matched += 1;
        inspected += rows.length;
        for (const raw of rows) {
          const notice = follower(raw);
          if (!notice) return fail("TikTok sent a notification in an unknown format.");
          if (!seen.has(notice.id)) { seen.add(notice.id); out.push(notice); }
        }
        if (list.has_more === 0 || list.has_more === 1 || typeof list.has_more === "boolean") hasMore = !!list.has_more;
      }
    }
    if (!matched) return fail("Missing the TikTok " + tab + " notifications response.");
    return result(out, inspected, hasMore);
  }

  if (mode === "project_dom") {
    const page = payload;
    if (!page || page.origin !== ORIGIN) return fail("Use the TikTok page.");
    if (page.signedIn === false) return { ok: true, inspectedCount: 0, output: { availability: "needs_sign_in" } };
    if (page.selectedTab !== tab) return fail("Open the " + tab + " tab in TikTok Activity.");
    if (!Array.isArray(page.rows)) return fail("Wait for TikTok Activity to load.");
    const out = [];
    for (const raw of page.rows) {
      const notice = row(raw);
      if (!notice) return fail("TikTok drew a notification in an unknown format.");
      if (KINDS[tab] && notice.kind !== KINDS[tab]) return fail("Wait for the TikTok " + tab + " tab to replace the list.");
      out.push(notice);
    }
    if (!out.length && page.empty !== true) return fail("Wait for TikTok Activity to load.");
    return result(out, page.rows.length, null);
  }
  return fail("Unsupported transform mode for tiktok.notifications.read@1.");
}
