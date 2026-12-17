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

function unwrapNetworkBodies(payload) {
  if (payload === null || typeof payload !== "object") return [];
  function decodeEntry(entry) {
    if (entry === null || typeof entry !== "object") return null;
    if (typeof entry.responseBody === "string") {
      try {
        const parsed = JSON.parse(entry.responseBody);
        return parsed && typeof parsed === "object" ? parsed : null;
      } catch (_) {
        return null;
      }
    }
    if ("body" in entry && ("url" in entry || "status" in entry || "sequence" in entry)) {
      if (entry.body && typeof entry.body === "object") return entry.body;
      if (typeof entry.body === "string") {
        try {
          const parsed = JSON.parse(entry.body);
          return parsed && typeof parsed === "object" ? parsed : null;
        } catch (_) {
          return null;
        }
      }
      return null;
    }
    return entry;
  }
  if (Array.isArray(payload)) {
    const out = [];
    for (const item of payload) {
      const decoded = decodeEntry(item);
      if (decoded) out.push(decoded);
    }
    return out;
  }
  if (Array.isArray(payload.exchanges)) return unwrapNetworkBodies(payload.exchanges);
  const single = decodeEntry(payload);
  return single ? [single] : [];
}

function parseCompactInt(raw) {
  if (typeof raw === "number") {
    if (!Number.isFinite(raw) || raw <= 0) return 0;
    return Math.min(Number.MAX_SAFE_INTEGER, Math.round(raw));
  }
  if (typeof raw !== "string") return 0;
  const cleaned = raw.trim().replace(/,/g, "");
  if (!cleaned) return 0;
  const m = cleaned.match(/^(\d+(?:\.\d+)?)\s*([KkMmBb])?$/);
  if (!m) return 0;
  let val = Number(m[1]);
  if (!Number.isFinite(val) || val < 0) return 0;
  const suffix = (m[2] || "").toUpperCase();
  if (suffix === "K") val *= 1000;
  else if (suffix === "M") val *= 1000000;
  else if (suffix === "B") val *= 1000000000;
  return Math.min(Number.MAX_SAFE_INTEGER, Math.round(val));
}

function normalizeHandle(raw) {
  if (typeof raw !== "string") return "";
  let s = raw.trim();
  if (s.startsWith("https://x.com/") || s.startsWith("https://twitter.com/")) {
    s = s.replace(/^https:\/\/(?:x|twitter)\.com\//, "");
  }
  while (s.startsWith("@") || s.startsWith("/")) {
    s = s.slice(1);
  }
  const slash = s.indexOf("/");
  if (slash !== -1) s = s.slice(0, slash);
  return /^[A-Za-z0-9_]{1,30}$/.test(s) ? s : "";
}

function isExternalHttpUrl(raw) {
  if (typeof raw !== "string") return false;
  const trimmed = raw.trim();
  const m = trimmed.match(/^https?:\/\/([^\/?#]+)(?:[\/?#]|$)/i);
  if (!m) return false;
  let host = m[1].toLowerCase();
  const colon = host.indexOf(":");
  if (colon !== -1) host = host.slice(0, colon);
  if (host.startsWith("www.")) host = host.slice(4);
  if (host.startsWith("mobile.")) host = host.slice(7);
  if (
    host === "t.co" ||
    host === "x.com" ||
    host.endsWith(".x.com") ||
    host === "twitter.com" ||
    host.endsWith(".twitter.com")
  ) {
    return false;
  }
  return host.length > 0;
}

function dedupeExternalUrls(candidates) {
  const seen = new Set();
  const result = [];
  for (const item of candidates) {
    if (typeof item !== "string") continue;
    const trimmed = item.trim();
    if (!isExternalHttpUrl(trimmed) || seen.has(trimmed)) continue;
    seen.add(trimmed);
    result.push(trimmed);
  }
  return result;
}

function classifyMediaKind(media, text) {
  const list = Array.isArray(media) ? media : [];
  const hasVideo = list.some((m) => m && (m.type === "video" || m.type === "animated_gif"));
  if (hasVideo) {
    return /\b(demo|walkthrough|screencast)\b/i.test(String(text || "")) ? "demo" : "video";
  }
  const hasImage = list.some((m) => m && m.type === "photo");
  if (hasImage) return "image";
  return "text";
}

function normalizeMediaItems(rawList) {
  if (!Array.isArray(rawList)) return [];
  const out = [];
  for (const item of rawList) {
    if (!item || typeof item !== "object") continue;
    const rawType = String(item.type || "").trim().toLowerCase();
    const type = rawType === "video" || rawType === "animated_gif" || rawType === "photo" ? rawType : "photo";
    let url = "";
    if ((type === "video" || type === "animated_gif") && item.video_info && Array.isArray(item.video_info.variants)) {
      let bestBitrate = -1;
      for (const v of item.video_info.variants) {
        if (!v || typeof v !== "object" || typeof v.url !== "string") continue;
        if (v.content_type && String(v.content_type).toLowerCase().includes("mp4")) {
          const br = typeof v.bitrate === "number" ? v.bitrate : 0;
          if (br >= bestBitrate) {
            bestBitrate = br;
            url = v.url.trim();
          }
        }
      }
    }
    if (!url) {
      url = String(item.url || item.media_url_https || item.media_url || "").trim();
    }
    if (!url) continue;
    const rawAlt = item.altText != null ? item.altText : item.ext_alt_text;
    const altText = typeof rawAlt === "string" && rawAlt.trim().length > 0 ? rawAlt.trim() : null;
    const orig = item.original_info && typeof item.original_info === "object" ? item.original_info : null;
    const large = item.sizes && item.sizes.large && typeof item.sizes.large === "object" ? item.sizes.large : null;
    const rawW = item.width != null ? item.width : (orig && orig.width != null ? orig.width : (large ? large.w : null));
    const rawH = item.height != null ? item.height : (orig && orig.height != null ? orig.height : (large ? large.h : null));
    const width = typeof rawW === "number" && Number.isFinite(rawW) && rawW > 0 ? Math.round(rawW) : null;
    const height = typeof rawH === "number" && Number.isFinite(rawH) && rawH > 0 ? Math.round(rawH) : null;
    out.push({ type, url, altText, width, height });
  }
  return out;
}

function extractGraphQLArticle(node) {
  if (!node || typeof node !== "object" || !node.article || typeof node.article !== "object") return null;
  const art = (node.article.article_results && node.article.article_results.result && typeof node.article.article_results.result === "object")
    ? node.article.article_results.result
    : node.article;
  const title = typeof art.title === "string" ? art.title.trim() : "";
  if (!title) return null;
  const id = String(art.rest_id || art.id || "").trim() || null;
  const preview = String(art.preview_text || art.previewText || "").trim() || null;
  return { id, title, previewText: preview };
}

function normalizeGraphQLUserNode(rawUser) {
  let node = rawUser;
  if (node && node.result && typeof node.result === "object") node = node.result;
  if (!node || typeof node !== "object") return null;
  if (node.__typename === "UserUnavailable") return null;
  const core = node.core && typeof node.core === "object" ? node.core : {};
  const legacy = node.legacy && typeof node.legacy === "object" ? node.legacy : {};
  const handle = normalizeHandle(core.screen_name || legacy.screen_name || "");
  if (!handle) return null;
  const id = String(node.rest_id || legacy.id_str || "").trim() || null;
  const name = String(core.name || legacy.name || handle).trim() || handle;
  const createdAt = String(core.created_at || legacy.created_at || "");
  const profileBio = node.profile_bio && typeof node.profile_bio === "object" ? node.profile_bio : {};
  const bio = String(
    typeof profileBio.description === "string"
      ? profileBio.description
      : (typeof legacy.description === "string" ? legacy.description : "")
  ).trim();
  const locObj = node.location && typeof node.location === "object" ? node.location : null;
  const location = String(
    (locObj && typeof locObj.location === "string" ? locObj.location : "") ||
    (typeof node.location === "string" ? node.location : "") ||
    (typeof legacy.location === "string" ? legacy.location : "")
  ).trim() || null;

  let website = null;
  const bioUrlEntities = profileBio.entities && profileBio.entities.url && Array.isArray(profileBio.entities.url.urls)
    ? profileBio.entities.url.urls : [];
  const legacyUrlEntities = legacy.entities && legacy.entities.url && Array.isArray(legacy.entities.url.urls)
    ? legacy.entities.url.urls : [];
  for (const u of bioUrlEntities.concat(legacyUrlEntities)) {
    if (u && typeof u === "object") {
      const cand = String(u.expanded_url || u.url || "").trim();
      if (/^https?:\/\//i.test(cand)) {
        website = cand;
        break;
      }
    }
  }
  if (!website && node.website && typeof node.website === "object" && typeof node.website.url === "string") {
    const w = node.website.url.trim();
    if (/^https?:\/\//i.test(w)) website = w;
  }

  const relCounts = node.relationship_counts && typeof node.relationship_counts === "object" ? node.relationship_counts : {};
  const tweetCounts = node.tweet_counts && typeof node.tweet_counts === "object" ? node.tweet_counts : {};
  const followersCount = parseCompactInt(
    relCounts.followers != null ? relCounts.followers : legacy.followers_count
  );
  const followingCount = parseCompactInt(
    relCounts.following != null ? relCounts.following : legacy.friends_count
  );
  const postCount = parseCompactInt(
    tweetCounts.tweets != null ? tweetCounts.tweets : legacy.statuses_count
  );
  const mediaPostCount = parseCompactInt(
    tweetCounts.media_tweets != null ? tweetCounts.media_tweets : legacy.media_count
  );
  const verified = Boolean(
    (node.verification && node.verification.verified) || legacy.verified
  );
  const blueVerified = Boolean(node.is_blue_verified);
  const pinnedIds = (node.pinned_items && Array.isArray(node.pinned_items.tweet_ids_str))
    ? node.pinned_items.tweet_ids_str
    : (Array.isArray(legacy.pinned_tweet_ids_str) ? legacy.pinned_tweet_ids_str : []);
  const pinnedTweetId = pinnedIds.length > 0 && /^\d+$/.test(String(pinnedIds[0]))
    ? String(pinnedIds[0])
    : null;
  const avatarUrl = String(
    (node.avatar && node.avatar.image_url) || legacy.profile_image_url_https || ""
  ).trim() || null;
  const bannerUrl = String(
    (node.banner && node.banner.image_url) || legacy.profile_banner_url || ""
  ).trim() || null;

  return {
    id,
    handle,
    name,
    bio,
    location,
    website,
    createdAt,
    followersCount,
    followingCount,
    postCount,
    mediaPostCount,
    verified,
    blueVerified,
    pinnedTweetId,
    avatarUrl,
    bannerUrl,
    permalink: "https://x.com/" + handle
  };
}

function unwrapGraphQLTweetNode(rawResult, quoteDepth) {
  const qDepth = typeof quoteDepth === "number" ? quoteDepth : 0;
  let node = rawResult;
  for (let depth = 0; depth < 4; depth += 1) {
    if (!node || typeof node !== "object") return null;
    if (node.__typename === "TweetTombstone" || node.__typename === "TweetUnavailable") return null;
    if (node.__typename === "TweetWithVisibilityResults" && node.tweet && typeof node.tweet === "object") {
      node = node.tweet;
      continue;
    }
    if (!node.rest_id && !node.legacy && node.tweet && typeof node.tweet === "object") {
      node = node.tweet;
      continue;
    }
    break;
  }
  if (!node || typeof node !== "object") return null;
  const legacy = node.legacy && typeof node.legacy === "object" ? node.legacy : {};
  const id = String(node.rest_id || legacy.id_str || "").trim();
  if (!/^\d+$/.test(id)) return null;

  let userNode = node.core && node.core.user_results && node.core.user_results.result;
  if (userNode && userNode.result && typeof userNode.result === "object") {
    userNode = userNode.result;
  }
  const userLegacy = userNode && userNode.legacy && typeof userNode.legacy === "object" ? userNode.legacy : {};
  const userCore = userNode && userNode.core && typeof userNode.core === "object" ? userNode.core : {};
  const authorHandle = normalizeHandle(userLegacy.screen_name || userCore.screen_name || "");
  if (!authorHandle) return null;
  const authorName = String(userLegacy.name || userCore.name || authorHandle).trim() || authorHandle;

  const noteResult = node.note_tweet && node.note_tweet.note_tweet_results && node.note_tweet.note_tweet_results.result;
  const noteText = noteResult && typeof noteResult.text === "string" ? noteResult.text : "";
  const text = noteText.length > 0
    ? noteText
    : (typeof legacy.full_text === "string" ? legacy.full_text : (typeof legacy.text === "string" ? legacy.text : ""));
  const createdAt = String(legacy.created_at || "");

  const rawUrlCandidates = [];
  const noteUrls = noteResult && noteResult.entity_set && Array.isArray(noteResult.entity_set.urls)
    ? noteResult.entity_set.urls
    : [];
  for (const u of noteUrls) {
    if (u && typeof u === "object") rawUrlCandidates.push(u.expanded_url || u.url || "");
  }
  const legacyUrls = legacy.entities && Array.isArray(legacy.entities.urls) ? legacy.entities.urls : [];
  for (const u of legacyUrls) {
    if (u && typeof u === "object") rawUrlCandidates.push(u.expanded_url || u.url || "");
  }
  const externalUrls = dedupeExternalUrls(rawUrlCandidates);

  const rawMedia = (legacy.extended_entities && Array.isArray(legacy.extended_entities.media))
    ? legacy.extended_entities.media
    : (legacy.entities && Array.isArray(legacy.entities.media) ? legacy.entities.media : []);
  const media = normalizeMediaItems(rawMedia);
  const mediaKind = classifyMediaKind(media, text);

  let quotedPost = null;
  if (qDepth === 0 && node.quoted_status_result && node.quoted_status_result.result) {
    const qUnwrapped = unwrapGraphQLTweetNode(node.quoted_status_result.result, 1);
    if (qUnwrapped && qUnwrapped.post) {
      quotedPost = {
        id: qUnwrapped.post.id,
        authorHandle: qUnwrapped.post.authorHandle,
        authorName: qUnwrapped.post.authorName,
        text: qUnwrapped.post.text,
        permalink: qUnwrapped.post.permalink
      };
    }
  }

  const article = extractGraphQLArticle(node);
  const conversationId = String(legacy.conversation_id_str || "").trim() || null;
  const inReplyToIdStr = String(legacy.in_reply_to_status_id_str || "").trim();
  const inReplyToHandleStr = normalizeHandle(legacy.in_reply_to_screen_name || "");

  const metrics = {
    replies: parseCompactInt(legacy.reply_count),
    reposts: parseCompactInt(legacy.retweet_count),
    likes: parseCompactInt(legacy.favorite_count),
    bookmarks: parseCompactInt(legacy.bookmark_count),
    views: parseCompactInt(node.views && node.views.count)
  };

  return {
    post: {
      id,
      authorHandle,
      authorName,
      createdAt,
      text,
      permalink: "https://x.com/" + authorHandle + "/status/" + id,
      externalUrls,
      mediaKind,
      media,
      quotedPost,
      article,
      conversationId,
      inReplyToId: inReplyToIdStr || null,
      inReplyToHandle: inReplyToHandleStr || null,
      metrics
    },
    inReplyToId: inReplyToIdStr,
    inReplyToHandle: inReplyToHandleStr
  };
}

function walkInstructionEntries(instructions, state) {
  for (const inst of instructions) {
    if (!inst || typeof inst !== "object") continue;
    const entries = [];
    if (inst.entry && typeof inst.entry === "object") entries.push(inst.entry);
    if (Array.isArray(inst.entries)) {
      for (const e of inst.entries) entries.push(e);
    }
    if (Array.isArray(inst.moduleItems)) {
      for (const m of inst.moduleItems) {
        entries.push({ content: m && m.item, promotedMetadata: m && m.promotedMetadata });
      }
    }
    for (const entry of entries) {
      if (!entry || typeof entry !== "object") continue;
      const entryId = typeof entry.entryId === "string" ? entry.entryId : "";
      if (entryId.startsWith("cursor-")) continue;
      const content = entry.content;
      if (!content || typeof content !== "object") continue;
      if (content.entryType === "TimelineTimelineCursor" || content.__typename === "TimelineTimelineCursor") {
        continue;
      }
      const promoted = Boolean(entry.promotedMetadata || content.promotedMetadata);
      if (content.itemContent && typeof content.itemContent === "object") {
        inspectItemContent(content.itemContent, promoted, state);
      }
      if (Array.isArray(content.items)) {
        for (const modItem of content.items) {
          const itemWrapper = modItem && modItem.item;
          const ic = itemWrapper && itemWrapper.itemContent;
          if (ic && typeof ic === "object") {
            inspectItemContent(ic, promoted || Boolean(modItem.promotedMetadata || itemWrapper.promotedMetadata), state);
          }
        }
      }
    }
  }
}

function inspectItemContent(itemContent, parentPromoted, state) {
  const isTweetItem = Boolean(
    itemContent.tweet_results ||
    itemContent.itemType === "TimelineTweet" ||
    itemContent.__typename === "TimelineTweet"
  );
  if (!isTweetItem) return;
  state.inspectedCount += 1;
  if (parentPromoted || itemContent.promotedMetadata) return;
  const rawResult = itemContent.tweet_results && itemContent.tweet_results.result;
  const unwrapped = unwrapGraphQLTweetNode(rawResult);
  if (!unwrapped) {
    const node = rawResult && (rawResult.tweet || rawResult);
    if (!node || !["TweetUnavailable", "TweetTombstone"].includes(node.__typename)) state.unreadableTweet = true;
    return;
  }
  if (state.seenIds.has(unwrapped.post.id)) return;
  state.seenIds.add(unwrapped.post.id);
  state.records.push(unwrapped);
}

function normalizeDomTweetSlice(payload) {
  if (!payload || typeof payload !== "object" || payload.containerFound !== true || !Array.isArray(payload.articles)) {
    return { ok: false, reason: "Missing X post container in DOM payload." };
  }
  const seenIds = new Set();
  const records = [];
  for (const raw of payload.articles) {
    if (!raw || typeof raw !== "object") continue;
    if (raw.isPromoted === true) continue;
    let id = String(raw.id || "").trim();
    let authorHandle = normalizeHandle(raw.authorHandle || "");
    if ((!id || !authorHandle) && typeof raw.permalink === "string") {
      const m = raw.permalink.match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
      if (m) {
        if (!authorHandle) authorHandle = normalizeHandle(m[1]);
        if (!id) id = m[2];
      }
    }
    if (!/^\d+$/.test(id) || !authorHandle || seenIds.has(id)) continue;
    seenIds.add(id);
    const authorName = String(raw.authorName || authorHandle).trim() || authorHandle;
    const createdAt = String(raw.createdAt || "");
    const text = String(raw.text || "");
    const externalUrls = dedupeExternalUrls(Array.isArray(raw.externalUrls) ? raw.externalUrls : []);
    const media = normalizeMediaItems(raw.media);
    const mediaKind = classifyMediaKind(media, text);
    let quotedPost = null;
    if (raw.quotedPost && typeof raw.quotedPost === "object") {
      const qHandle = normalizeHandle(raw.quotedPost.authorHandle || "");
      const qId = String(raw.quotedPost.id || "").trim();
      const qText = String(raw.quotedPost.text || "");
      if (qHandle || qText) {
        quotedPost = {
          id: /^\d+$/.test(qId) ? qId : null,
          authorHandle: qHandle || null,
          authorName: String(raw.quotedPost.authorName || qHandle || "").trim() || null,
          text: qText,
          permalink: qHandle && /^\d+$/.test(qId) ? ("https://x.com/" + qHandle + "/status/" + qId) : null
        };
      }
    }
    let article = null;
    if (raw.article && typeof raw.article === "object" && typeof raw.article.title === "string" && raw.article.title.trim()) {
      article = {
        id: typeof raw.article.id === "string" && raw.article.id.trim() ? raw.article.id.trim() : null,
        title: raw.article.title.trim(),
        previewText: typeof raw.article.previewText === "string" && raw.article.previewText.trim() ? raw.article.previewText.trim() : null
      };
    }
    const conversationId = typeof raw.conversationId === "string" && /^\d+$/.test(raw.conversationId.trim()) ? raw.conversationId.trim() : null;
    const inReplyToIdStr = typeof raw.inReplyToId === "string" && /^\d+$/.test(raw.inReplyToId.trim()) ? raw.inReplyToId.trim() : "";
    const inReplyToHandleStr = normalizeHandle(raw.inReplyToHandle || "");
    const rawMetrics = raw.metrics && typeof raw.metrics === "object" ? raw.metrics : {};
    const metrics = {
      replies: parseCompactInt(raw.replyCount !== undefined ? raw.replyCount : rawMetrics.replies),
      reposts: parseCompactInt(raw.repostCount !== undefined ? raw.repostCount : rawMetrics.reposts),
      likes: parseCompactInt(raw.likeCount !== undefined ? raw.likeCount : rawMetrics.likes),
      bookmarks: parseCompactInt(raw.bookmarkCount !== undefined ? raw.bookmarkCount : rawMetrics.bookmarks),
      views: parseCompactInt(raw.viewCount !== undefined ? raw.viewCount : rawMetrics.views)
    };
    records.push({
      post: {
        id,
        authorHandle,
        authorName,
        createdAt,
        text,
        permalink: "https://x.com/" + authorHandle + "/status/" + id,
        externalUrls,
        mediaKind,
        media,
        quotedPost,
        article,
        conversationId,
        inReplyToId: inReplyToIdStr || null,
        inReplyToHandle: inReplyToHandleStr || null,
        metrics
      },
      inReplyToId: inReplyToIdStr,
      inReplyToHandle: inReplyToHandleStr
    });
  }
  if (!records.length && payload.articles.some((a) => !a || a.isPromoted !== true)) {
    return { ok: false, reason: "Missing X post container in DOM payload." };
  }
  return {
    ok: true,
    inspectedCount: payload.articles.length,
    records
  };
}
function findTimelineInstructions(body) {
  const homeUrt = body && body.data && body.data.home && body.data.home.home_timeline_urt;
  if (homeUrt && Array.isArray(homeUrt.instructions)) return homeUrt.instructions;
  const timelineResp = body && body.data && body.data.timeline_response && body.data.timeline_response.timeline;
  if (timelineResp && Array.isArray(timelineResp.instructions)) return timelineResp.instructions;
  return null;
}

function unwrapNetworkExchangesWithURL(payload) {
  const entries = [];
  const pushEntry = (url, body) => {
    if (!body || typeof body !== "object") return;
    entries.push({ url: typeof url === "string" ? url : "", body });
  };
  if (Array.isArray(payload)) {
    for (const item of payload) {
      if (item && typeof item === "object" && item.body && typeof item.body === "object") {
        pushEntry(item.url, item.body);
      } else if (item && typeof item === "object") {
        pushEntry("", item);
      }
    }
  } else if (payload && typeof payload === "object") {
    if (payload.body && typeof payload.body === "object") {
      pushEntry(payload.url, payload.body);
    } else {
      pushEntry("", payload);
    }
  }
  return entries;
}

function classifyTimelineFeed(url) {
  if (typeof url !== "string" || !url) return "untagged";
  if (url.indexOf("HomeLatestTimeline") !== -1) return "following";
  if (url.indexOf("HomeTimeline") !== -1) return "for_you";
  return "untagged";
}

function interleaveRecords(primary, secondary) {
  const out = [];
  const seen = new Set();
  const maxLen = Math.max(primary.length, secondary.length);
  for (let i = 0; i < maxLen; i += 1) {
    if (i < primary.length && !seen.has(primary[i].post.id)) {
      seen.add(primary[i].post.id);
      out.push(primary[i]);
    }
    if (i < secondary.length && !seen.has(secondary[i].post.id)) {
      seen.add(secondary[i].post.id);
      out.push(secondary[i]);
    }
  }
  return out;
}

function recognizesInstructions(instructions) {
  const hasContent = (entry) => {
    const c = entry && entry.content;
    return c && (c.itemContent || Array.isArray(c.items) || c.cursorType || c.entryType === "TimelineTimelineCursor");
  };
  return !instructions.length || instructions.some((i) => i && (
    i.type === "TimelineTerminateTimeline" || i.type === "TimelineClearCache" || hasContent(i.entry) ||
    (Array.isArray(i.entries) && (!i.entries.length || i.entries.some(hasContent))) ||
    (Array.isArray(i.moduleItems) && (!i.moduleItems.length || i.moduleItems.some((m) => m && m.item)))
  ));
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const maxItems = clampInt(params.maxItems, 30, 1, 200);
  const requestedFeed = String(params.feed || "active").trim().toLowerCase();

  if (envelope.mode === "project_network") {
    const exchanges = unwrapNetworkExchangesWithURL(envelope.payload);
    const containerExchanges = [];
    for (const ex of exchanges) {
      const instructions = findTimelineInstructions(ex.body);
      if (instructions && recognizesInstructions(instructions)) {
        containerExchanges.push({
          feed: classifyTimelineFeed(ex.url),
          instructions
        });
      }
    }
    if (containerExchanges.length === 0) {
      return { ok: false, reason: "Missing X home timeline instructions container in network payload." };
    }

    const hasTaggedFeeds = containerExchanges.some((e) => e.feed === "for_you" || e.feed === "following");
    if (requestedFeed === "following" || requestedFeed === "for_you") {
      const matching = hasTaggedFeeds
        ? containerExchanges.filter((e) => e.feed === requestedFeed)
        : containerExchanges;
      if (matching.length === 0) {
        return { ok: false, reason: "Missing X timeline exchange for requested feed '" + requestedFeed + "'." };
      }
      const state = { inspectedCount: 0, seenIds: new Set(), records: [] };
      for (const ex of matching) {
        walkInstructionEntries(ex.instructions, state);
      }
      if (state.unreadableTweet && !state.records.length) return { ok: false, reason: "X returned posts in an unrecognized format." };
      return {
        ok: true,
        inspectedCount: state.inspectedCount,
        output: {
          items: state.records.slice(0, maxItems).map((r) => r.post)
        }
      };
    }

    if (requestedFeed === "both" && hasTaggedFeeds) {
      const forYouState = { inspectedCount: 0, seenIds: new Set(), records: [] };
      const followingState = { inspectedCount: 0, seenIds: new Set(), records: [] };
      const otherState = { inspectedCount: 0, seenIds: new Set(), records: [] };
      for (const ex of containerExchanges) {
        if (ex.feed === "following") {
          walkInstructionEntries(ex.instructions, followingState);
        } else if (ex.feed === "for_you") {
          walkInstructionEntries(ex.instructions, forYouState);
        } else {
          walkInstructionEntries(ex.instructions, otherState);
        }
      }
      const balanced = interleaveRecords(forYouState.records, followingState.records);
      const merged = interleaveRecords(balanced, otherState.records);
      if (!merged.length && (forYouState.unreadableTweet || followingState.unreadableTweet || otherState.unreadableTweet)) {
        return { ok: false, reason: "X returned posts in an unrecognized format." };
      }
      const totalInspected = forYouState.inspectedCount + followingState.inspectedCount + otherState.inspectedCount;
      return {
        ok: true,
        inspectedCount: totalInspected,
        output: {
          items: merged.slice(0, maxItems).map((r) => r.post)
        }
      };
    }

    const state = { inspectedCount: 0, seenIds: new Set(), records: [] };
    for (const ex of containerExchanges) {
      walkInstructionEntries(ex.instructions, state);
    }
    if (state.unreadableTweet && !state.records.length) return { ok: false, reason: "X returned posts in an unrecognized format." };
    return {
      ok: true,
      inspectedCount: state.inspectedCount,
      output: {
        items: state.records.slice(0, maxItems).map((r) => r.post)
      }
    };
  }

  if (envelope.mode === "project_dom") {
    const dom = normalizeDomTweetSlice(envelope.payload);
    if (!dom.ok) return dom;
    return {
      ok: true,
      inspectedCount: dom.inspectedCount,
      output: {
        items: dom.records.slice(0, maxItems).map((r) => r.post)
      }
    };
  }

  if (envelope.mode === "build_fetch") {
    return { ok: false, reason: "Warm fetch is disabled for x.timeline.read@1." };
  }

  return { ok: false, reason: "Unsupported transform mode." };
}
