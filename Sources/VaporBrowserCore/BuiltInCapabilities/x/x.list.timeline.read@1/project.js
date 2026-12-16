function clampInt(value, fallback, minVal, maxVal) {
  const n = Number(value);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(minVal, Math.min(maxVal, Math.trunc(n)));
}

function unwrapNetworkBodies(payload) {
  if (!payload || typeof payload !== 'object') return [];
  function decodeEntry(entry) {
    if (!entry || typeof entry !== 'object') return null;
    if (typeof entry.responseBody === 'string') {
      try {
        const parsed = JSON.parse(entry.responseBody);
        return parsed && typeof parsed === 'object' ? parsed : null;
      } catch (_) { return null; }
    }
    if ('body' in entry && ('url' in entry || 'status' in entry || 'sequence' in entry)) {
      if (entry.body && typeof entry.body === 'object') return entry.body;
      if (typeof entry.body === 'string') {
        try {
          const parsed = JSON.parse(entry.body);
          return parsed && typeof parsed === 'object' ? parsed : null;
        } catch (_) { return null; }
      }
      return null;
    }
    return entry;
  }
  if (Array.isArray(payload)) {
    const out = [];
    for (const item of payload) {
      const dec = decodeEntry(item);
      if (dec) out.push(dec);
    }
    return out;
  }
  if (Array.isArray(payload.exchanges)) return unwrapNetworkBodies(payload.exchanges);
  const single = decodeEntry(payload);
  return single ? [single] : [];
}

function parseCompactInt(raw) {
  if (typeof raw === 'number') {
    if (!Number.isFinite(raw) || raw <= 0) return 0;
    return Math.min(Number.MAX_SAFE_INTEGER, Math.round(raw));
  }
  if (typeof raw !== 'string') return 0;
  const cleaned = raw.trim().replace(/,/g, '');
  if (!cleaned) return 0;
  const m = cleaned.match(/^(\d+(?:\.\d+)?)\s*([KkMmBb])?$/);
  if (!m) return 0;
  let val = Number(m[1]);
  if (!Number.isFinite(val) || val < 0) return 0;
  const suf = (m[2] || '').toUpperCase();
  if (suf === 'K') val *= 1000;
  else if (suf === 'M') val *= 1000000;
  else if (suf === 'B') val *= 1000000000;
  return Math.min(Number.MAX_SAFE_INTEGER, Math.round(val));
}

function classifyMediaKind(media, text) {
  const list = Array.isArray(media) ? media : [];
  if (list.some((m) => m && (m.type === 'video' || m.type === 'animated_gif'))) {
    return /\b(demo|walkthrough|screencast)\b/i.test(String(text || '')) ? 'demo' : 'video';
  }
  if (list.some((m) => m && m.type === 'photo')) return 'image';
  return 'text';
}

function isExternalHttpUrl(raw) {
  if (typeof raw !== 'string') return false;
  const m = raw.trim().match(/^https?:\/\/([^\/?#]+)(?:[\/?#]|$)/i);
  if (!m) return false;
  let host = m[1].toLowerCase().split(':')[0];
  if (host.startsWith('www.')) host = host.slice(4);
  if (host.startsWith('mobile.')) host = host.slice(7);
  if (host === 't.co' || host === 'x.com' || host.endsWith('.x.com') || host === 'twitter.com' || host.endsWith('.twitter.com')) {
    return false;
  }
  return host.length > 0;
}

function dedupeExternalUrls(list) {
  const seen = new Set();
  const out = [];
  for (const item of (Array.isArray(list) ? list : [])) {
    if (typeof item !== 'string') continue;
    const t = item.trim();
    if (!isExternalHttpUrl(t) || seen.has(t)) continue;
    seen.add(t);
    out.push(t);
  }
  return out;
}

function unwrapTweetResult(raw) {
  if (!raw || typeof raw !== 'object') return null;
  if (raw.__typename === 'TweetWithVisibilityResults' && raw.tweet) return unwrapTweetResult(raw.tweet);
  if (raw.result && typeof raw.result === 'object') return unwrapTweetResult(raw.result);
  return raw;
}

function normalizeGraphQLTweet(raw) {
  const t = unwrapTweetResult(raw);
  if (!t || typeof t !== 'object') return null;
  const legacy = t.legacy || {};
  const id = String(t.rest_id || legacy.id_str || '').trim();
  if (!/^[0-9]{1,32}$/.test(id)) return null;
  const userObj = (t.core && t.core.user_results && t.core.user_results.result) || {};
  const userLegacy = userObj.legacy || {};
  const userCore = userObj.core || {};
  const authorHandle = String(userCore.screen_name || userLegacy.screen_name || '').trim();
  const authorName = String(userCore.name || userLegacy.name || authorHandle).trim();
  const noteText = t.note_tweet && t.note_tweet.note_tweet_results && t.note_tweet.note_tweet_results.result && t.note_tweet.note_tweet_results.result.text;
  const text = String(noteText || legacy.full_text || legacy.text || '').trim();
  const createdAt = String(legacy.created_at || '').trim();
  const rawUrls = (legacy.entities && Array.isArray(legacy.entities.urls))
    ? legacy.entities.urls.map((u) => (u && (u.expanded_url || u.url)) || '')
    : [];
  const externalUrls = dedupeExternalUrls(rawUrls);
  const rawMedia = (legacy.extended_entities && Array.isArray(legacy.extended_entities.media))
    ? legacy.extended_entities.media
    : ((legacy.entities && Array.isArray(legacy.entities.media)) ? legacy.entities.media : []);
  const media = [];
  for (const m of rawMedia) {
    if (!m || typeof m !== 'object') continue;
    const mt = String(m.type || 'photo').toLowerCase();
    const type = (mt === 'video' || mt === 'animated_gif' || mt === 'photo') ? mt : 'photo';
    let url = String(m.media_url_https || m.media_url || '').trim();
    if ((type === 'video' || type === 'animated_gif') && m.video_info && Array.isArray(m.video_info.variants)) {
      let best = -1;
      for (const v of m.video_info.variants) {
        if (v && typeof v.url === 'string' && String(v.content_type || '').includes('mp4')) {
          const br = typeof v.bitrate === 'number' ? v.bitrate : 0;
          if (br >= best) { best = br; url = v.url.trim(); }
        }
      }
    }
    media.push({
      type,
      url,
      altText: typeof m.ext_alt_text === 'string' && m.ext_alt_text.trim() ? m.ext_alt_text.trim() : null,
      width: (m.original_info && m.original_info.width) || null,
      height: (m.original_info && m.original_info.height) || null
    });
  }
  return {
    id,
    authorHandle,
    authorName: authorName || authorHandle,
    createdAt,
    text,
    permalink: authorHandle ? ('https://x.com/' + authorHandle + '/status/' + id) : ('https://x.com/i/status/' + id),
    externalUrls,
    media,
    mediaKind: classifyMediaKind(media, text),
    replyCount: parseCompactInt(legacy.reply_count),
    repostCount: parseCompactInt(legacy.retweet_count),
    likeCount: parseCompactInt(legacy.favorite_count),
    bookmarkCount: parseCompactInt(legacy.bookmark_count),
    viewCount: parseCompactInt(t.views && t.views.count)
  };
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== 'object') {
    return { ok: false, reason: 'invalid_envelope' };
  }
  const mode = envelope.mode;
  const params = envelope.params || {};
  const listId = String(params.listId || '').trim();
  if (!/^[0-9]{1,32}$/.test(listId)) {
    return { ok: false, reason: 'listId must be a numeric X List ID.' };
  }
  const maxItems = clampInt(params.maxItems, 30, 1, 100);

  if (mode === 'project_network') {
    const bodies = unwrapNetworkBodies(envelope.payload);
    let sawTimeline = false;
    let nextCursor = null;
    let listName = null;
    const items = [];
    const seen = new Set();

    for (const body of bodies) {
      const listObj = body && body.data && body.data.list;
      if (listObj && typeof listObj.name === 'string' && listObj.name.trim() && !listName) {
        listName = listObj.name.trim();
      }
      const tl = listObj && listObj.tweets_timeline && listObj.tweets_timeline.timeline;
      const instructions = tl && Array.isArray(tl.instructions) ? tl.instructions : null;
      if (!instructions) continue;
      sawTimeline = true;
      for (const inst of instructions) {
        if (!inst || typeof inst !== 'object') continue;
        const entries = Array.isArray(inst.entries) ? inst.entries : (inst.entry ? [inst.entry] : []);
        for (const entry of entries) {
          if (!entry || typeof entry !== 'object') continue;
          const content = entry.content || {};
          if (content.cursorType === 'Bottom' && typeof content.value === 'string' && content.value.trim()) {
            nextCursor = content.value.trim();
            continue;
          }
          if (content.itemContent && content.itemContent.promotedMetadata) continue;
          if (content.itemContent && content.itemContent.tweet_results) {
            const norm = normalizeGraphQLTweet(content.itemContent.tweet_results);
            if (norm && !seen.has(norm.id)) {
              seen.add(norm.id);
              items.push(norm);
            }
          } else if (Array.isArray(content.items)) {
            for (const sub of content.items) {
              const ic = sub && sub.item && sub.item.itemContent;
              if (!ic || ic.promotedMetadata || !ic.tweet_results) continue;
              const norm = normalizeGraphQLTweet(ic.tweet_results);
              if (norm && !seen.has(norm.id)) {
                seen.add(norm.id);
                items.push(norm);
              }
            }
          }
        }
      }
    }

    if (!sawTimeline) {
      return { ok: false, reason: 'schema_drift: Missing data.list.tweets_timeline.timeline.instructions.' };
    }
    const sliced = items.slice(0, maxItems);
    return {
      ok: true,
      inspectedCount: sliced.length,
      output: {
        listId,
        listName,
        source: 'graphql',
        count: sliced.length,
        nextCursor,
        items: sliced
      }
    };
  }

  if (mode === 'project_dom') {
    const dom = envelope.payload || {};
    if (dom.pageListId !== listId) {
      return { ok: false, reason: 'list_page_mismatch' };
    }
    if (dom.containerFound !== true) {
      return { ok: false, reason: 'list_container_missing' };
    }
    const rawArticles = Array.isArray(dom.articles) ? dom.articles : [];
    const items = [];
    const seen = new Set();
    for (const a of rawArticles) {
      if (!a || typeof a !== 'object' || a.isPromoted === true) continue;
      const id = String(a.id || '').trim();
      if (!/^[0-9]{1,32}$/.test(id) || seen.has(id)) continue;
      seen.add(id);
      const media = Array.isArray(a.media) ? a.media : [];
      const text = String(a.text || '').trim();
      items.push({
        id,
        authorHandle: String(a.authorHandle || '').trim(),
        authorName: String(a.authorName || a.authorHandle || '').trim(),
        createdAt: String(a.createdAt || '').trim(),
        text,
        permalink: String(a.permalink || ('https://x.com/i/status/' + id)),
        externalUrls: dedupeExternalUrls(a.externalUrls),
        media,
        mediaKind: classifyMediaKind(media, text),
        replyCount: parseCompactInt(a.replyCount),
        repostCount: parseCompactInt(a.repostCount),
        likeCount: parseCompactInt(a.likeCount),
        bookmarkCount: parseCompactInt(a.bookmarkCount),
        viewCount: parseCompactInt(a.viewCount)
      });
      if (items.length >= maxItems) break;
    }
    const listName = String(dom.listName || '').trim() || null;
    if (items.length === 0 && dom.emptyState === true && !listName) {
      return { ok: false, reason: 'list_not_found' };
    }
    return {
      ok: true,
      inspectedCount: items.length,
      output: {
        listId,
        listName,
        source: 'dom',
        count: items.length,
        nextCursor: null,
        items
      }
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
