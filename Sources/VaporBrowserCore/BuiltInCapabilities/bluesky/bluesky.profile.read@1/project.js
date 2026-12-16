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
    return { ok: false, reason: "Invalid transform envelope for bluesky.profile.read@1." };
  }
  const params = envelope.params || {};
  const wantedActor = normalizeBskyActor(params.handle || "");
  if (!wantedActor) {
    return { ok: false, reason: "Parameter handle must be a valid Bluesky handle or DID." };
  }

  if (envelope.mode === "project_network") {
    const exchanges = unwrapNetworkExchanges(envelope.payload);
    for (let i = exchanges.length - 1; i >= 0; i -= 1) {
      const ex = exchanges[i];
      if (ex.status !== null && (ex.status < 200 || ex.status >= 300)) continue;
      if (ex.url && ex.url.indexOf("app.bsky.actor.getProfile") === -1) continue;
      const body = ex.body;
      if (!body || typeof body !== "object") continue;
      const handle = typeof body.handle === "string" ? body.handle.toLowerCase() : "";
      const did = typeof body.did === "string" ? body.did : "";
      if (!handle && !did) continue;
      const matched = wantedActor.startsWith("did:")
        ? (did === wantedActor)
        : (handle === wantedActor);
      if (!matched) continue;

      const viewer = body.viewer && typeof body.viewer === "object" ? body.viewer : {};
      const verification = body.verification && typeof body.verification === "object" ? body.verification : {};
      return {
        ok: true,
        inspectedCount: 1,
        output: {
          did: did || null,
          handle: handle || null,
          displayName: typeof body.displayName === "string" && body.displayName.trim() ? body.displayName.trim() : (handle || did),
          description: typeof body.description === "string" ? body.description : "",
          avatarUrl: typeof body.avatar === "string" ? body.avatar : null,
          bannerUrl: typeof body.banner === "string" ? body.banner : null,
          followersCount: parseCompactInt(body.followersCount),
          followsCount: parseCompactInt(body.followsCount),
          postsCount: parseCompactInt(body.postsCount),
          createdAt: typeof body.createdAt === "string" ? body.createdAt : "",
          pinnedPostUri: body.pinnedPost && typeof body.pinnedPost.uri === "string" ? body.pinnedPost.uri : null,
          verifiedStatus: typeof verification.verifiedStatus === "string" ? verification.verifiedStatus : "none",
          viewerFollowing: Boolean(viewer.following),
          viewerFollowedBy: Boolean(viewer.followedBy),
          viewerMuted: Boolean(viewer.muted),
          viewerBlocked: Boolean(viewer.blocking),
          permalink: "https://bsky.app/profile/" + (handle || did)
        }
      };
    }
    return { ok: false, reason: "Missing matching Bluesky getProfile XRPC response for " + wantedActor + "." };
  }

  if (envelope.mode === "project_dom") {
    const dom = envelope.payload;
    if (!dom || typeof dom !== "object" || dom.containerFound === false) {
      return { ok: false, reason: "Missing Bluesky profile container in DOM payload." };
    }
    const pathname = decodePathname(dom.pathname || "").toLowerCase();
    const expected = "/profile/" + wantedActor.toLowerCase();
    if (pathname !== expected && !pathname.startsWith(expected + "/")) {
      return { ok: false, reason: "Bluesky tab pathname does not match requested profile " + wantedActor + "." };
    }
    if (dom.notFound === true) {
      return { ok: false, reason: "Requested Bluesky profile could not be resolved or is suspended." };
    }
    const displayName = String(dom.displayName || "").trim() || wantedActor;
    return {
      ok: true,
      inspectedCount: 1,
      output: {
        did: wantedActor.startsWith("did:") ? wantedActor : null,
        handle: wantedActor.startsWith("did:") ? null : wantedActor,
        displayName,
        description: String(dom.description || "").trim(),
        avatarUrl: null,
        bannerUrl: null,
        followersCount: parseCompactInt(dom.followersText),
        followsCount: parseCompactInt(dom.followsText),
        postsCount: 0,
        createdAt: "",
        pinnedPostUri: null,
        verifiedStatus: "none",
        viewerFollowing: Boolean(dom.viewerFollowing),
        viewerFollowedBy: false,
        viewerMuted: false,
        viewerBlocked: false,
        permalink: "https://bsky.app/profile/" + wantedActor
      }
    };
  }

  return { ok: false, reason: "Unsupported transform mode for bluesky.profile.read@1." };
}

