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

function matchesAnchorPost(postView, wantedActor, wantedRkey) {
  if (!postView || postView.rkey !== wantedRkey) return false;
  if (wantedActor.startsWith("did:")) {
    return postView.authorDid === wantedActor;
  }
  return postView.authorHandle === wantedActor;
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope for bluesky.post.read@1." };
  }
  const params = envelope.params || {};
  const wantedActor = normalizeBskyActor(params.handle || "");
  const wantedRkey = typeof params.rkey === "string" ? params.rkey.trim() : "";
  const maxReplies = clampInt(params.maxReplies, 30, 0, 100);
  if (!wantedActor) {
    return { ok: false, reason: "Parameter handle must be a valid Bluesky handle or DID." };
  }
  if (!/^[A-Za-z0-9_-]{3,64}$/.test(wantedRkey)) {
    return { ok: false, reason: "Parameter rkey must be a valid ATProto post record key." };
  }

  if (envelope.mode === "project_network") {
    const exchanges = unwrapNetworkExchanges(envelope.payload);
    for (let i = exchanges.length - 1; i >= 0; i -= 1) {
      const ex = exchanges[i];
      if (ex.status !== null && (ex.status < 200 || ex.status >= 300)) continue;
      if (ex.url && ex.url.indexOf("getPostThread") === -1) continue;
      const body = ex.body;
      if (!body || !body.thread) continue;

      // Format 1: app.bsky.unspecced.getPostThreadV2 (flat array of { depth, uri, value: { post } })
      if (Array.isArray(body.thread)) {
        let anchorPost = null;
        const parents = [];
        const replies = [];
        let inspectedCount = 0;

        for (const item of body.thread) {
          inspectedCount += 1;
          if (!item || typeof item !== "object") continue;
          if (typeof item.depth !== "number" || !Number.isFinite(item.depth)) continue;
          const postObj = item.value && typeof item.value === "object" ? item.value.post : null;
          if (!postObj) continue;
          const norm = normalizePostView(postObj, null);
          if (!norm) continue;
          const depth = item.depth;
          if (depth === 0) {
            anchorPost = norm;
          } else if (depth < 0) {
            parents.push({ depth, post: norm });
          } else {
            replies.push(norm);
          }
        }
        if (anchorPost && matchesAnchorPost(anchorPost, wantedActor, wantedRkey)) {
          parents.sort((a, b) => a.depth - b.depth);
          const slicedReplies = replies.slice(0, maxReplies);
          return {
            ok: true,
            inspectedCount,
            output: {
              url: anchorPost.permalink,
              post: anchorPost,
              parents: parents.map((p) => p.post),
              replies: slicedReplies,
              replyCountReturned: slicedReplies.length
            }
          };
        }
        continue;
      }

      // Format 2: standard app.bsky.feed.getPostThread (recursive { post, parent, replies })
      if (typeof body.thread === "object" && body.thread.post) {
        const anchorPost = normalizePostView(body.thread.post, null);
        if (!anchorPost || !matchesAnchorPost(anchorPost, wantedActor, wantedRkey)) {
          continue;
        }
        let inspectedCount = 1;
        const parents = [];
        let curParent = body.thread.parent;
        let guard = 0;
        while (curParent && typeof curParent === "object" && guard < 32) {
          guard += 1;
          inspectedCount += 1;
          if (curParent.post) {
            const p = normalizePostView(curParent.post, null);
            if (p) parents.unshift(p);
          }
          curParent = curParent.parent;
        }
        const replies = [];
        const queue = Array.isArray(body.thread.replies) ? body.thread.replies.slice() : [];
        let qIdx = 0;
        while (qIdx < queue.length && qIdx < 400) {
          const node = queue[qIdx];
          qIdx += 1;
          inspectedCount += 1;
          if (!node || typeof node !== "object") continue;
          if (node.post) {
            const rp = normalizePostView(node.post, null);
            if (rp) replies.push(rp);
          }
          if (Array.isArray(node.replies)) {
            for (const child of node.replies) {
              if (queue.length < 400) queue.push(child);
            }
          }
        }
        const slicedReplies = replies.slice(0, maxReplies);
        return {
          ok: true,
          inspectedCount,
          output: {
            url: anchorPost.permalink,
            post: anchorPost,
            parents,
            replies: slicedReplies,
            replyCountReturned: slicedReplies.length
          }
        };
      }
    }
    return {
      ok: false,
      reason: "Missing matching Bluesky thread XRPC response for " + wantedActor + " post " + wantedRkey + "."
    };
  }

  if (envelope.mode === "project_dom") {
    const dom = envelope.payload;
    if (!dom || typeof dom !== "object" || dom.containerFound !== true) {
      return { ok: false, reason: "Missing Bluesky postThreadScreen container in DOM payload." };
    }
    const pathname = decodePathname(dom.pathname || "").toLowerCase();
    const expectedPath = "/profile/" + wantedActor.toLowerCase() + "/post/" + wantedRkey.toLowerCase();
    if (pathname !== expectedPath && pathname !== expectedPath + "/") {
      return { ok: false, reason: "Bluesky tab pathname does not match requested post " + wantedActor + "/" + wantedRkey + "." };
    }
    if (dom.notFound === true) {
      return { ok: false, reason: "Requested Bluesky post was deleted or not found." };
    }
    if (!dom.anchor || typeof dom.anchor !== "object" || !(dom.anchor.authorHandle || dom.anchor.rkey || dom.anchor.text)) {
      return { ok: false, reason: "Missing anchor post item in Bluesky thread DOM payload." };
    }
    const anchorHandle = String(dom.anchor.authorHandle || "").toLowerCase();
    if ((dom.anchor.rkey && dom.anchor.rkey !== wantedRkey) ||
        (anchorHandle && !wantedActor.startsWith("did:") && anchorHandle !== wantedActor.toLowerCase())) {
      return { ok: false, reason: "Bluesky anchor does not match the requested post." };
    }
    const toDomPost = (raw, fallbackHandle, fallbackDid, fallbackRkey) => {
      const obj = (raw && typeof raw === "object") ? raw : {};
      const handle = (typeof obj.authorHandle === "string" && obj.authorHandle ? obj.authorHandle.toLowerCase() : fallbackHandle) || null;
      const did = fallbackDid || null;
      const rkey = (typeof obj.rkey === "string" && obj.rkey ? obj.rkey : fallbackRkey) || null;
      const actorSeg = handle || did;
      return {
        uri: null,
        cid: null,
        rkey,
        permalink: actorSeg && rkey ? ("https://bsky.app/profile/" + actorSeg + "/post/" + rkey) : "",
        authorHandle: handle,
        authorDid: did,
        authorDisplayName: handle || did || "",
        text: typeof obj.text === "string" ? obj.text.trim() : "",
        createdAt: "",
        metrics: {
          replies: parseCompactInt(obj.replyCount),
          reposts: parseCompactInt(obj.repostCount),
          likes: parseCompactInt(obj.likeCount),
          quotes: parseCompactInt(obj.quoteCount),
          bookmarks: parseCompactInt(obj.bookmarkCount)
        },
        isRepost: false,
        repostedByHandle: null,
        isPinned: false,
        replyParentUri: null,
        embedType: null,
        media: []
      };
    };
    const anchor = toDomPost(
      dom.anchor,
      wantedActor.startsWith("did:") ? null : wantedActor,
      wantedActor.startsWith("did:") ? wantedActor : null,
      wantedRkey
    );
    const parents = (Array.isArray(dom.parents) ? dom.parents : [])
      .filter((p) => p && typeof p === "object")
      .map((p) => toDomPost(p, null, null, null));
    const replies = (Array.isArray(dom.replies) ? dom.replies : [])
      .filter((r) => r && typeof r === "object")
      .map((r) => toDomPost(r, null, null, null))
      .slice(0, maxReplies);
    return {
      ok: true,
      inspectedCount: 1 + parents.length + (Array.isArray(dom.replies) ? dom.replies.length : 0),
      output: {
        url: anchor.permalink,
        post: anchor,
        parents,
        replies,
        replyCountReturned: replies.length
      }
    };
  }

  return { ok: false, reason: "Unsupported transform mode for bluesky.post.read@1." };
}

