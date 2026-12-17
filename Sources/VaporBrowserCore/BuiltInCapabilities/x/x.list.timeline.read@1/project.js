function clampInt(value, fallback, minVal, maxVal) {
  const n = Number(value);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(minVal, Math.min(maxVal, Math.trunc(n)));
}

function unwrapNetworkExchanges(payload) {
  if (!payload || typeof payload !== 'object') return [];
  function decodeEntry(entry) {
    if (!entry || typeof entry !== 'object') return null;
    const url = typeof entry.url === 'string' ? entry.url : '';
    if (typeof entry.responseBody === 'string') {
      try {
        const parsed = JSON.parse(entry.responseBody);
        return parsed && typeof parsed === 'object' ? { url, body: parsed } : null;
      } catch (_) { return null; }
    }
    if ('body' in entry && ('url' in entry || 'status' in entry || 'sequence' in entry)) {
      if (entry.body && typeof entry.body === 'object') return { url, body: entry.body };
      if (typeof entry.body === 'string') {
        try {
          const parsed = JSON.parse(entry.body);
          return parsed && typeof parsed === 'object' ? { url, body: parsed } : null;
        } catch (_) { return null; }
      }
      return null;
    }
    return { url, body: entry };
  }
  if (Array.isArray(payload)) {
    const out = [];
    for (const item of payload) {
      const dec = decodeEntry(item);
      if (dec) out.push(dec);
    }
    return out;
  }
  if (Array.isArray(payload.exchanges)) return unwrapNetworkExchanges(payload.exchanges);
  const single = decodeEntry(payload);
  return single ? [single] : [];
}

function parseQueryVariables(url) {
  if (typeof url !== 'string' || !url.includes('variables=')) return null;
  const idx = url.indexOf('?');
  if (idx === -1) return null;
  const query = url.slice(idx + 1).split('#')[0];
  for (const part of query.split('&')) {
    const eq = part.indexOf('=');
    const k = eq >= 0 ? part.slice(0, eq) : part;
    if (k !== 'variables') continue;
    const rawVal = eq >= 0 ? part.slice(eq + 1) : '';
    try {
      const decoded = decodeURIComponent(rawVal.replace(/\+/g, ' '));
      const parsed = JSON.parse(decoded);
      if (parsed && typeof parsed === 'object') return parsed;
    } catch (_) {
      return null;
    }
  }
  return null;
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

function normalizeGraphQLTweet(t) {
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
    quotedPost: null,
    article: null,
    replyCount: parseCompactInt(legacy.reply_count),
    repostCount: parseCompactInt(legacy.retweet_count),
    likeCount: parseCompactInt(legacy.favorite_count),
    bookmarkCount: parseCompactInt(legacy.bookmark_count),
    viewCount: parseCompactInt(t.views && t.views.count)
  };
}

function recognizesInstructions(instructions) {
  const hasContent = (entry) => {
    const c = entry && entry.content;
    return c && (c.itemContent || Array.isArray(c.items) || c.cursorType || c.entryType === 'TimelineTimelineCursor');
  };
  return !instructions.length || instructions.some((i) => i && (
    i.type === 'TimelineTerminateTimeline' || i.type === 'TimelineClearCache' || hasContent(i.entry) ||
    (Array.isArray(i.entries) && (!i.entries.length || i.entries.some(hasContent))) ||
    (Array.isArray(i.moduleItems) && (!i.moduleItems.length || i.moduleItems.some((m) => m && m.item)))
  ));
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
    const exchanges = unwrapNetworkExchanges(envelope.payload);
    let sawAnyTimeline = false;
    let sawMatchingTimeline = false;
    let nextCursor = null;
    let listName = null;
    const items = [];
    const seen = new Set();
    let unreadableTweet = false;
    const addPost = (item) => {
      if (!item || item.promotedMetadata) return;
      if (!item.tweet_results && item.itemType !== 'TimelineTweet' && item.__typename !== 'TimelineTweet') return;
      const node = unwrapTweetResult(item.tweet_results);
      if (node && ['TweetUnavailable', 'TweetTombstone'].includes(node.__typename)) return;
      const post = normalizeGraphQLTweet(node);
      if (!post) {
        unreadableTweet = true;
      } else if (!seen.has(post.id)) {
        seen.add(post.id);
        items.push(post);
      }
    };

    for (const ex of exchanges) {
      const body = ex && ex.body;
      const listObj = body && body.data && body.data.list;
      const tl = listObj && listObj.tweets_timeline && listObj.tweets_timeline.timeline;
      const instructions = tl && Array.isArray(tl.instructions) ? tl.instructions : null;
      if (!instructions || !recognizesInstructions(instructions)) continue;
      sawAnyTimeline = true;

      // Verify listId parity against query variables and response payload when present.
      const vars = parseQueryVariables(ex.url);
      if (vars && vars.listId !== undefined && String(vars.listId).trim() !== listId) {
        continue;
      }
      const respListId = String(listObj.id_str || listObj.id || '').trim();
      if (respListId && respListId !== listId) {
        continue;
      }
      sawMatchingTimeline = true;
      if (typeof listObj.name === 'string' && listObj.name.trim() && !listName) {
        listName = listObj.name.trim();
      }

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
          if (entry.promotedMetadata || content.promotedMetadata) continue;
          addPost(content.itemContent);
          if (Array.isArray(content.items)) {
            for (const sub of content.items) {
              if (!sub || sub.promotedMetadata || !sub.item || sub.item.promotedMetadata) continue;
              addPost(sub.item.itemContent);
            }
          }
        }
      }
    }

    if (!sawMatchingTimeline) {
      if (sawAnyTimeline) {
        return { ok: false, reason: 'list_id_mismatch: Captured ListLatestTweetsTimeline did not match requested listId ' + listId + '.' };
      }
      return { ok: false, reason: 'schema_drift: Missing data.list.tweets_timeline.timeline.instructions.' };
    }
    if (unreadableTweet && !items.length) return { ok: false, reason: 'X returned posts in an unrecognized format.' };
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
    if (dom.containerFound !== true || !Array.isArray(dom.articles)) {
      return { ok: false, reason: 'list_container_missing' };
    }
    const rawArticles = dom.articles;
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
        quotedPost: (a.quotedPost && typeof a.quotedPost === 'object') ? a.quotedPost : null,
        article: (a.article && typeof a.article === 'object') ? a.article : null,
        replyCount: parseCompactInt(a.replyCount),
        repostCount: parseCompactInt(a.repostCount),
        likeCount: parseCompactInt(a.likeCount),
        bookmarkCount: parseCompactInt(a.bookmarkCount),
        viewCount: parseCompactInt(a.viewCount)
      });
      if (items.length >= maxItems) break;
    }
    if (!items.length && rawArticles.some((a) => !a || a.isPromoted !== true)) {
      return { ok: false, reason: 'list_container_missing' };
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
