function clampInt(value, fallback, minVal, maxVal) {
  if (typeof value === "number" && Number.isFinite(value)) {
    const n = Math.trunc(value);
    return Math.max(minVal, Math.min(maxVal, n));
  }
  if (typeof value === "string" && value.trim().length > 0) {
    const parsed = Number(value.trim());
    if (Number.isFinite(parsed)) {
      return Math.max(minVal, Math.min(maxVal, Math.trunc(parsed)));
    }
  }
  return fallback;
}

function parseCompactInt(raw) {
  if (typeof raw === "number") {
    if (!Number.isFinite(raw) || raw <= 0) return 0;
    return Math.min(Number.MAX_SAFE_INTEGER, Math.round(raw));
  }
  if (typeof raw !== "string") return 0;
  const cleaned = raw.trim().replace(/,/g, "");
  if (!cleaned) return 0;
  const m = cleaned.match(/(\d+(?:\.\d+)?)\s*([KkMmBb])?/);
  if (!m) return 0;
  let val = Number(m[1]);
  if (!Number.isFinite(val) || val < 0) return 0;
  const suffix = (m[2] || "").toUpperCase();
  if (suffix === "K") val *= 1000;
  else if (suffix === "M") val *= 1000000;
  else if (suffix === "B") val *= 1000000000;
  return Math.min(Number.MAX_SAFE_INTEGER, Math.round(val));
}

function normalizeBskyActor(raw) {
  if (typeof raw !== "string") return "";
  let s = raw.trim();
  if (!s) return "";
  if (s.startsWith("https://bsky.app/profile/")) {
    s = s.slice("https://bsky.app/profile/".length);
  }
  while (s.startsWith("@") || s.startsWith("/")) {
    s = s.slice(1);
  }
  const slash = s.indexOf("/");
  if (slash !== -1) s = s.slice(0, slash);
  const q = s.indexOf("?");
  if (q !== -1) s = s.slice(0, q);
  s = s.trim();
  if (/^did:[a-z0-9]+:[A-Za-z0-9._:%-]{4,128}$/.test(s)) {
    return s;
  }
  const lower = s.toLowerCase();
  if (/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/.test(lower)) {
    return lower;
  }
  return "";
}

function decodePathname(rawPath) {
  const s = String(rawPath || "");
  if (!s) return "";
  return s.split("/").map((seg) => {
    try { return decodeURIComponent(seg); } catch (_) { return seg; }
  }).join("/");
}

function parseQueryParams(rawUrl) {
  const out = {};
  if (typeof rawUrl !== "string") return out;
  const qIdx = rawUrl.indexOf("?");
  if (qIdx < 0) return out;
  let query = rawUrl.slice(qIdx + 1);
  const hashIdx = query.indexOf("#");
  if (hashIdx >= 0) query = query.slice(0, hashIdx);
  if (!query) return out;
  const parts = query.split("&");
  for (const part of parts) {
    if (!part) continue;
    const eq = part.indexOf("=");
    const rawKey = eq >= 0 ? part.slice(0, eq) : part;
    const rawVal = eq >= 0 ? part.slice(eq + 1) : "";
    let k = rawKey;
    let v = rawVal;
    try { k = decodeURIComponent(rawKey.replace(/\+/g, " ")); } catch (_) {}
    try { v = decodeURIComponent(rawVal.replace(/\+/g, " ")); } catch (_) {}
    if (k && !(k in out)) out[k] = v;
  }
  return out;
}

function unwrapNetworkExchanges(payload) {
  if (payload === null || typeof payload !== "object") return [];
  function decodeOne(entry) {
    if (entry === null || typeof entry !== "object") return null;
    const url = typeof entry.url === "string" ? entry.url : "";
    const status = typeof entry.status === "number" ? entry.status : null;
    if (typeof entry.responseBody === "string") {
      try {
        const parsed = JSON.parse(entry.responseBody);
        return parsed && typeof parsed === "object" ? { url, status, body: parsed } : null;
      } catch (_) {
        return null;
      }
    }
    if ("body" in entry && ("url" in entry || "status" in entry || "sequence" in entry || "method" in entry)) {
      if (entry.body && typeof entry.body === "object") {
        return { url, status, body: entry.body };
      }
      if (typeof entry.body === "string") {
        try {
          const parsed = JSON.parse(entry.body);
          return parsed && typeof parsed === "object" ? { url, status, body: parsed } : null;
        } catch (_) {
          return null;
        }
      }
      return null;
    }
    return { url, status, body: entry };
  }
  if (Array.isArray(payload)) {
    const out = [];
    for (const item of payload) {
      const dec = decodeOne(item);
      if (dec) out.push(dec);
    }
    return out;
  }
  if (Array.isArray(payload.exchanges)) return unwrapNetworkExchanges(payload.exchanges);
  const single = decodeOne(payload);
  return single ? [single] : [];
}

function rkeyFromAtUri(uri) {
  if (typeof uri !== "string") return "";
  const m = uri.match(/\/app\.bsky\.feed\.post\/([A-Za-z0-9_-]{3,64})$/);
  return m ? m[1] : "";
}

function extractPostMedia(embed) {
  const media = [];
  if (!embed || typeof embed !== "object") return { embedType: null, media };
  const t = typeof embed.$type === "string" ? embed.$type : null;
  if (Array.isArray(embed.images)) {
    for (const img of embed.images) {
      if (!img || typeof img !== "object") continue;
      const url = String(img.fullsize || img.thumb || "").trim();
      if (!url) continue;
      media.push({
        type: "image",
        url,
        altText: typeof img.alt === "string" && img.alt.trim() ? img.alt.trim() : null
      });
    }
  }
  if (embed.playlist && typeof embed.playlist === "string") {
    media.push({
      type: "video",
      url: embed.playlist,
      altText: typeof embed.alt === "string" && embed.alt.trim() ? embed.alt.trim() : null
    });
  }
  if (embed.media && typeof embed.media === "object") {
    const nested = extractPostMedia(embed.media);
    for (const item of nested.media) media.push(item);
  }
  return { embedType: t, media };
}

function normalizePostView(post, reason) {
  if (!post || typeof post !== "object") return null;
  const uri = typeof post.uri === "string" ? post.uri : "";
  const rkey = rkeyFromAtUri(uri);
  const author = (post.author && typeof post.author === "object") ? post.author : {};
  const authorHandle = typeof author.handle === "string" ? author.handle.toLowerCase() : "";
  const authorDid = typeof author.did === "string" ? author.did : "";
  const authorDisplayName = typeof author.displayName === "string" && author.displayName.trim()
    ? author.displayName.trim()
    : (authorHandle || authorDid || "");
  if (!uri && !rkey) return null;
  const record = (post.record && typeof post.record === "object") ? post.record : {};
  const text = typeof record.text === "string" ? record.text : "";
  const createdAt = typeof record.createdAt === "string"
    ? record.createdAt
    : (typeof post.indexedAt === "string" ? post.indexedAt : "");
  const replyParentUri = record.reply && record.reply.parent && typeof record.reply.parent.uri === "string"
    ? record.reply.parent.uri
    : null;
  const embedInfo = extractPostMedia(post.embed);
  const reasonType = reason && typeof reason === "object" && typeof reason.$type === "string" ? reason.$type : "";
  const isRepost = reasonType === "app.bsky.feed.defs#reasonRepost";
  const isPinned = reasonType === "app.bsky.feed.defs#reasonPin";
  const repostedByHandle = isRepost && reason.by && typeof reason.by.handle === "string"
    ? reason.by.handle.toLowerCase()
    : null;
  const actorSegment = authorHandle || authorDid;
  const permalink = actorSegment && rkey
    ? ("https://bsky.app/profile/" + actorSegment + "/post/" + rkey)
    : "";
  return {
    uri: uri || null,
    cid: typeof post.cid === "string" ? post.cid : null,
    rkey: rkey || null,
    permalink,
    authorHandle: authorHandle || null,
    authorDid: authorDid || null,
    authorDisplayName,
    text,
    createdAt,
    metrics: {
      replies: parseCompactInt(post.replyCount),
      reposts: parseCompactInt(post.repostCount),
      likes: parseCompactInt(post.likeCount),
      quotes: parseCompactInt(post.quoteCount),
      bookmarks: parseCompactInt(post.bookmarkCount)
    },
    isRepost,
    repostedByHandle,
    isPinned,
    replyParentUri,
    embedType: embedInfo.embedType,
    media: embedInfo.media
  };
}

const MENTION_REASONS = new Set(["mention", "reply", "quote"]);

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope for bluesky.notifications.read@1." };
  }
  const params = envelope.params || {};
  const filter = typeof params.filter === "string" && params.filter.trim() ? params.filter.trim().toLowerCase() : "all";
  if (filter !== "all" && filter !== "mentions") {
    return { ok: false, reason: "Parameter filter must be all or mentions." };
  }
  const maxItems = clampInt(params.maxItems, 25, 1, 100);

  // The manifest no longer taps these responses. A signed-in page calls the person's PDS,
  // which the tap does not read, and a signed-out page makes no such call.
  if (envelope.mode === "project_network") {
    const exchanges = unwrapNetworkExchanges(envelope.payload);
    let matched = false;
    let inspectedCount = 0;
    let unreadCount = 0;
    let cursor = null;
    const seen = new Set();
    const items = [];

    for (const ex of exchanges) {
      if (ex.status !== null && (ex.status < 200 || ex.status >= 300)) continue;
      if (ex.url && ex.url.indexOf("app.bsky.notification.listNotifications") === -1) continue;
      const body = ex.body;
      if (!body || !Array.isArray(body.notifications)) continue;
      matched = true;
      if (typeof body.cursor === "string" && body.cursor.length > 0) cursor = body.cursor;
      for (const notif of body.notifications) {
        inspectedCount += 1;
        if (!notif || typeof notif !== "object") continue;
        const uri = typeof notif.uri === "string" ? notif.uri : "";
        if (!uri || seen.has(uri)) continue;
        seen.add(uri);
        const reason = typeof notif.reason === "string" ? notif.reason.toLowerCase() : "unknown";
        if (filter === "mentions" && !MENTION_REASONS.has(reason)) continue;
        const isRead = notif.isRead === true;
        if (!isRead) unreadCount += 1;
        const author = notif.author && typeof notif.author === "object" ? notif.author : {};
        const authorHandle = typeof author.handle === "string" ? author.handle.toLowerCase() : null;
        const authorDid = typeof author.did === "string" ? author.did : null;
        const authorDisplayName = typeof author.displayName === "string" && author.displayName.trim()
          ? author.displayName.trim()
          : (authorHandle || authorDid || "");
        const record = notif.record && typeof notif.record === "object" ? notif.record : {};
        const rkey = rkeyFromAtUri(uri);
        const permalink = authorHandle && rkey
          ? ("https://bsky.app/profile/" + authorHandle + "/post/" + rkey)
          : (authorHandle ? ("https://bsky.app/profile/" + authorHandle) : "");
        items.push({
          uri,
          cid: typeof notif.cid === "string" ? notif.cid : null,
          reason,
          reasonSubject: typeof notif.reasonSubject === "string" ? notif.reasonSubject : null,
          authorHandle,
          authorDid,
          authorDisplayName,
          text: typeof record.text === "string" ? record.text : "",
          isRead,
          indexedAt: typeof notif.indexedAt === "string" ? notif.indexedAt : "",
          permalink
        });
      }
    }
    if (!matched || (filter === "mentions" && items.length === 0)) {
      return { ok: false, reason: "Missing Bluesky listNotifications XRPC response in network tap." };
    }
    const sliced = items.slice(0, maxItems);
    return {
      ok: true,
      inspectedCount,
      output: {
        filter,
        count: sliced.length,
        unreadCount,
        cursor,
        items: sliced
      }
    };
  }

  if (envelope.mode === "project_dom") {
    const dom = envelope.payload;
    if (!dom || typeof dom !== "object" || dom.containerFound !== true || !Array.isArray(dom.items)) {
      return { ok: false, reason: "Missing Bluesky notificationsScreen container in DOM payload." };
    }
    const pathname = decodePathname(dom.pathname || "").toLowerCase();
    if (pathname !== "/notifications" && pathname !== "/notifications/") {
      return { ok: false, reason: "Bluesky tab pathname is not /notifications." };
    }
    const activeTab = typeof dom.activeTab === "string" ? dom.activeTab.trim().toLowerCase() : "";
    if (filter === "mentions" && activeTab !== "mentions" && activeTab !== "replies") {
      return { ok: false, reason: "Bluesky notifications Replies/Mentions tab was not active during DOM extraction." };
    }
    if (filter === "all" && activeTab !== "all") {
      return { ok: false, reason: "Bluesky notifications All tab was not active during DOM extraction." };
    }
    const rawItems = dom.items.filter((it) => it && (it.authorHandle || it.text));
    if (dom.items.length && !rawItems.length) {
      return { ok: false, reason: "Missing Bluesky notificationsScreen container in DOM payload." };
    }
    const items = rawItems.slice(0, maxItems).map((it) => ({
      uri: null,
      cid: null,
      reason: typeof it.reason === "string" ? it.reason : "unknown",
      reasonSubject: null,
      authorHandle: it.authorHandle ? String(it.authorHandle).toLowerCase() : null,
      authorDid: null,
      authorDisplayName: it.authorHandle || "",
      text: String(it.text || "").trim(),
      isRead: null,
      indexedAt: "",
      permalink: String(it.permalink || "")
    }));
    return {
      ok: true,
      inspectedCount: rawItems.length,
      output: {
        filter,
        count: items.length,
        unreadCount: null,
        cursor: null,
        items
      }
    };
  }

  return { ok: false, reason: "Unsupported transform mode for bluesky.notifications.read@1." };
}

