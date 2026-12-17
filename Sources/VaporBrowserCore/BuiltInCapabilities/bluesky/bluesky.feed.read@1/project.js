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

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope for bluesky.feed.read@1." };
  }
  const params = envelope.params || {};
  const maxItems = clampInt(params.maxItems, 20, 1, 100);
  const rawHandle = typeof params.handle === "string" ? params.handle.trim() : "";
  const wantedActor = rawHandle ? normalizeBskyActor(rawHandle) : "";
  if (rawHandle && !wantedActor) {
    return { ok: false, reason: "Parameter handle must be a valid Bluesky handle or DID." };
  }
  const feedKind = wantedActor ? "author" : "timeline";

  if (envelope.mode === "project_network") {
    const exchanges = unwrapNetworkExchanges(envelope.payload);
    const didByHandle = {};
    for (const ex of exchanges) {
      if (ex.status !== null && (ex.status < 200 || ex.status >= 300)) continue;
      if (ex.url && ex.url.indexOf("app.bsky.actor.getProfile") !== -1 && ex.body && typeof ex.body.handle === "string" && typeof ex.body.did === "string") {
        didByHandle[ex.body.handle.toLowerCase()] = ex.body.did;
      }
    }
    const resolvedDid = wantedActor && !wantedActor.startsWith("did:") ? (didByHandle[wantedActor] || "") : wantedActor;

    let matchedFeedContainer = false;
    let inspectedCount = 0;
    let cursor = null;
    const seen = new Set();
    const items = [];

    for (const ex of exchanges) {
      if (ex.status !== null && (ex.status < 200 || ex.status >= 300)) continue;
      const body = ex.body;
      if (!body || !Array.isArray(body.feed)) continue;
      const url = ex.url || "";
      const isAuthorEndpoint = url.indexOf("app.bsky.feed.getAuthorFeed") !== -1;
      const isHomeEndpoint = url.indexOf("app.bsky.feed.getTimeline") !== -1 || url.indexOf("app.bsky.feed.getFeed") !== -1;

      if (wantedActor) {
        if (url && !isAuthorEndpoint) continue;
        const qp = parseQueryParams(url);
        const queryActor = typeof qp.actor === "string" ? qp.actor.trim() : "";
        if (queryActor) {
          if (wantedActor.startsWith("did:")) {
            if (queryActor !== wantedActor) continue;
          } else if (queryActor.startsWith("did:")) {
            if (resolvedDid) {
              if (queryActor !== resolvedDid) continue;
            } else if (body.feed.length > 0) {
              const matchesActor = body.feed.some((entry) => {
                const postHandle = entry && entry.post && entry.post.author && typeof entry.post.author.handle === "string"
                  ? entry.post.author.handle.toLowerCase() : "";
                const repostHandle = entry && entry.reason && entry.reason.by && typeof entry.reason.by.handle === "string"
                  ? entry.reason.by.handle.toLowerCase() : "";
                return postHandle === wantedActor || repostHandle === wantedActor;
              });
              if (!matchesActor) continue;
            } else {
              continue;
            }
          } else if (queryActor.toLowerCase() !== wantedActor) {
            continue;
          }
        }
      } else {
        if (url && !isHomeEndpoint) continue;
      }

      matchedFeedContainer = true;
      if (typeof body.cursor === "string" && body.cursor.length > 0) {
        cursor = body.cursor;
      }
      for (const entry of body.feed) {
        inspectedCount += 1;
        if (!entry || typeof entry !== "object" || !entry.post) continue;
        const post = normalizePostView(entry.post, entry.reason);
        if (!post) continue;
        const dedupeKey = post.uri || (post.authorHandle + ":" + post.rkey);
        if (seen.has(dedupeKey)) continue;
        seen.add(dedupeKey);
        items.push(post);
      }
    }

    if (!matchedFeedContainer || (inspectedCount && !items.length)) {
      return {
        ok: false,
        reason: wantedActor
          ? ("Missing matching Bluesky getAuthorFeed response for " + wantedActor + ".")
          : "Missing Bluesky home timeline XRPC response in network tap."
      };
    }

    return {
      ok: true,
      inspectedCount,
      output: {
        feedKind,
        handle: wantedActor || null,
        count: Math.min(items.length, maxItems),
        cursor,
        items: items.slice(0, maxItems)
      }
    };
  }

  if (envelope.mode === "project_dom") {
    const dom = envelope.payload;
    if (!dom || typeof dom !== "object") {
      return { ok: false, reason: "Missing Bluesky DOM payload." };
    }
    const pathname = decodePathname(dom.pathname || "").toLowerCase();
    if (wantedActor) {
      const expectedPrefix = "/profile/" + wantedActor.toLowerCase();
      if (pathname !== expectedPrefix && pathname !== expectedPrefix + "/") {
        return { ok: false, reason: "Bluesky tab pathname does not match requested profile " + wantedActor + "." };
      }
    } else if (pathname !== "/") {
      return { ok: false, reason: "Bluesky tab pathname does not match the home feed." };
    } else if (dom.signedOut === true && (!Array.isArray(dom.items) || dom.items.length === 0)) {
      return { ok: false, reason: "Bluesky home feed requires a signed-in profile." };
    }
    if (dom.containerFound !== true || !Array.isArray(dom.items)) {
      return { ok: false, reason: "Missing Bluesky feed container in DOM payload." };
    }
    const rawItems = dom.items;
    const seen = new Set();
    const items = [];
    for (const raw of rawItems) {
      if (!raw || typeof raw !== "object") continue;
      const authorHandle = typeof raw.authorHandle === "string" ? raw.authorHandle.toLowerCase() : "";
      const rkey = typeof raw.rkey === "string" ? raw.rkey : "";
      const text = typeof raw.text === "string" ? raw.text.trim() : "";
      if (!authorHandle && !text) continue;
      const key = rkey ? (authorHandle + ":" + rkey) : (authorHandle + ":" + text.slice(0, 64));
      if (seen.has(key)) continue;
      seen.add(key);
      items.push({
        uri: null,
        cid: null,
        rkey: rkey || null,
        permalink: typeof raw.permalink === "string" ? raw.permalink : "",
        authorHandle: authorHandle || null,
        authorDid: null,
        authorDisplayName: authorHandle || "",
        text,
        createdAt: "",
        metrics: {
          replies: parseCompactInt(raw.replyCount),
          reposts: parseCompactInt(raw.repostCount),
          likes: parseCompactInt(raw.likeCount),
          quotes: parseCompactInt(raw.quoteCount),
          bookmarks: parseCompactInt(raw.bookmarkCount)
        },
        isRepost: false,
        repostedByHandle: null,
        isPinned: false,
        replyParentUri: null,
        embedType: null,
        media: []
      });
    }
    if (rawItems.length && !items.length) {
      return { ok: false, reason: "Missing Bluesky feed container in DOM payload." };
    }
    return {
      ok: true,
      inspectedCount: rawItems.length,
      output: {
        feedKind,
        handle: wantedActor || null,
        count: Math.min(items.length, maxItems),
        cursor: null,
        items: items.slice(0, maxItems)
      }
    };
  }

  return { ok: false, reason: "Unsupported transform mode for bluesky.feed.read@1." };
}

