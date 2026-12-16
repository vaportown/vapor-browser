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

const RANGE_DAY_BOUNDS = {
  '7d': [5, 9],
  '2w': [12, 17],
  '4w': [25, 33],
  '3m': [75, 105],
  '1y': [340, 390]
};

function exchangeMatchesRequestedRange(url, range) {
  const vars = parseQueryVariables(url);
  if (!vars) return true;
  const fromMs = Number(vars.current_from);
  const toMs = Number(vars.current_to);
  if (!Number.isFinite(fromMs) || !Number.isFinite(toMs) || toMs <= fromMs) {
    return true;
  }
  const spanDays = (toMs - fromMs) / 86400000;
  const bounds = RANGE_DAY_BOUNDS[range];
  if (!bounds) return true;
  return spanDays >= bounds[0] && spanDays <= bounds[1];
}

function toSafeInt(raw) {
  if (typeof raw === 'number' && Number.isFinite(raw)) return Math.round(raw);
  if (typeof raw === 'string' && /^-?\d+(?:\.\d+)?$/.test(raw.trim())) {
    const n = Number(raw.trim());
    if (Number.isFinite(n)) return Math.round(n);
  }
  return null;
}

function parseCompactCount(raw) {
  if (typeof raw === 'number' && Number.isFinite(raw)) return Math.round(raw);
  if (typeof raw !== 'string') return null;
  const s = raw.trim().replace(/,/g, '');
  const m = s.match(/^(\d+(?:\.\d+)?)\s*([KkMmBb])?$/);
  if (!m) return null;
  let val = Number(m[1]);
  if (!Number.isFinite(val)) return null;
  const suf = (m[2] || '').toUpperCase();
  if (suf === 'K') val *= 1000;
  else if (suf === 'M') val *= 1000000;
  else if (suf === 'B') val *= 1000000000;
  return Math.round(val);
}

function formatUtcDate(tsMs) {
  const n = Number(tsMs);
  if (!Number.isFinite(n) || n <= 0) return '';
  // Pure integer UTC civil date from Unix ms (Howard Hinnant's algorithm; sandbox has no Date global).
  const z = Math.floor(n / 86400000) + 719468;
  const era = Math.floor((z >= 0 ? z : z - 146096) / 146097);
  const doe = z - era * 146097;
  const yoe = Math.floor((doe - Math.floor(doe / 1460) + Math.floor(doe / 36524) - Math.floor(doe / 146096)) / 365);
  let y = yoe + era * 400;
  const doy = doe - (365 * yoe + Math.floor(yoe / 4) - Math.floor(yoe / 100));
  const mp = Math.floor((5 * doy + 2) / 153);
  const d = doy - Math.floor((153 * mp + 2) / 5) + 1;
  const m = mp + (mp < 10 ? 3 : -9);
  if (m <= 2) y += 1;
  return String(y).padStart(4, '0') + '-' + String(m).padStart(2, '0') + '-' + String(d).padStart(2, '0');
}

function aggregateEngagementRows(rows) {
  const totals = {
    impressions: 0,
    likes: 0,
    replies: 0,
    reposts: 0,
    quotes: 0,
    bookmarks: 0,
    shares: 0,
    profileVisits: 0,
    detailExpands: 0,
    linkClicks: 0,
    mediaEngagements: 0,
    follows: 0,
    unfollows: 0,
    postsCreated: 0,
    repliesCreated: 0,
    quotesCreated: 0
  };
  const byDay = {};
  const list = Array.isArray(rows) ? rows : [];
  for (const row of list) {
    if (!row || typeof row !== 'object') continue;
    const type = String(row.engagement_type || '').trim();
    const count = toSafeInt(row.count);
    if (!type || count === null) continue;
    const date = formatUtcDate(row.timestamp);
    let day = null;
    if (date) {
      if (!byDay[date]) {
        byDay[date] = {
          date,
          impressions: 0,
          engagements: 0,
          likes: 0,
          replies: 0,
          reposts: 0,
          quotes: 0,
          bookmarks: 0,
          shares: 0,
          profileVisits: 0,
          follows: 0,
          unfollows: 0,
          postsCreated: 0,
          repliesCreated: 0
        };
      }
      day = byDay[date];
    }
    if (type === 'Displayed') { totals.impressions += count; if (day) day.impressions += count; }
    else if (type === 'Fav') { totals.likes += count; if (day) { day.likes += count; day.engagements += count; } }
    else if (type === 'Reply') { totals.replies += count; if (day) { day.replies += count; day.engagements += count; } }
    else if (type === 'Retweet') { totals.reposts += count; if (day) { day.reposts += count; day.engagements += count; } }
    else if (type === 'QuoteTweet') { totals.quotes += count; if (day) { day.quotes += count; day.engagements += count; } }
    else if (type === 'Bookmark') { totals.bookmarks += count; if (day) { day.bookmarks += count; day.engagements += count; } }
    else if (type === 'Share') { totals.shares += count; if (day) { day.shares += count; day.engagements += count; } }
    else if (type === 'ProfilePic' || type === 'ScreenName' || type === 'UserName') { totals.profileVisits += count; if (day) { day.profileVisits += count; day.engagements += count; } }
    else if (type === 'Detail') { totals.detailExpands += count; if (day) day.engagements += count; }
    else if (type === 'Url' || type === 'CardUrlClick') { totals.linkClicks += count; if (day) day.engagements += count; }
    else if (type === 'EmbeddedMedia') { totals.mediaEngagements += count; if (day) day.engagements += count; }
    else if (type === 'Follow') { totals.follows += count; if (day) day.follows += count; }
    else if (type === 'Unfollow') { totals.unfollows += count; if (day) day.unfollows += count; }
    else if (type === 'TweetCreate') { totals.postsCreated += count; if (day) day.postsCreated += count; }
    else if (type === 'ReplyCreate') { totals.repliesCreated += count; if (day) day.repliesCreated += count; }
    else if (type === 'QuoteCreate') { totals.quotesCreated += count; }
  }
  const engagements = totals.likes + totals.replies + totals.reposts + totals.quotes + totals.bookmarks
    + totals.shares + totals.profileVisits + totals.detailExpands + totals.linkClicks + totals.mediaEngagements;
  const engagementRatePercent = totals.impressions > 0
    ? Math.round((engagements / totals.impressions) * 10000) / 100
    : 0;
  const dailySeries = Object.keys(byDay).sort().map((k) => byDay[k]);
  return {
    metrics: {
      impressions: totals.impressions,
      engagements,
      engagementRatePercent,
      likes: totals.likes,
      replies: totals.replies,
      reposts: totals.reposts,
      quotes: totals.quotes,
      bookmarks: totals.bookmarks,
      shares: totals.shares,
      profileVisits: totals.profileVisits,
      follows: totals.follows,
      unfollows: totals.unfollows,
      postsCreated: totals.postsCreated,
      repliesCreated: totals.repliesCreated,
      quotesCreated: totals.quotesCreated
    },
    dailySeries
  };
}

function sumLegacyMediaMetrics(rows) {
  const out = { videoViews: 0, mediaViews: 0 };
  const list = Array.isArray(rows) ? rows : [];
  for (const row of list) {
    const vals = row && Array.isArray(row.metric_values) ? row.metric_values : [];
    for (const mv of vals) {
      if (!mv || typeof mv !== 'object') continue;
      const t = String(mv.metric_type || '').trim();
      const v = toSafeInt(mv.metric_value);
      if (v === null) continue;
      if (t === 'VideoViews') out.videoViews += v;
      else if (t === 'MediaViews') out.mediaViews += v;
    }
  }
  return out;
}

function extractOdometerCleanedMetric(cleanedText, labelRegex) {
  const re = new RegExp(labelRegex.source + '\\s+([0-9][0-9.,]*[KkMmBb]?)(?!\\s*%)(?=$|[^0-9A-Za-z.,%])', 'i');
  const m = cleanedText.match(re);
  return m ? parseCompactCount(m[1]) : null;
}

function extractPercentMetric(cleanedText, labelRegex) {
  const re = new RegExp(labelRegex.source + '\\s+([0-9]+(?:\\.[0-9]+)?)\\s*%', 'i');
  const m = cleanedText.match(re);
  if (!m) return null;
  const n = Number(m[1]);
  return Number.isFinite(n) ? n : null;
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== 'object') {
    return { ok: false, reason: 'invalid_envelope' };
  }
  const mode = envelope.mode;
  const params = envelope.params || {};
  const range = String(params.range || '7d').trim().toLowerCase();
  if (!['7d', '2w', '4w', '3m', '1y'].includes(range)) {
    return { ok: false, reason: 'range must be one of: 7d, 2w, 4w, 3m, 1y.' };
  }

  if (mode === 'project_network') {
    const exchanges = unwrapNetworkExchanges(envelope.payload);
    let sawOverviewShape = false;
    let chosen = null;
    for (let i = exchanges.length - 1; i >= 0; i -= 1) {
      const ex = exchanges[i];
      const b = ex && ex.body;
      const res = b && b.data && b.data.viewer_v2 && b.data.viewer_v2.user_results && b.data.viewer_v2.user_results.result;
      if (res && typeof res === 'object' && (
        Array.isArray(res.current_time_series)
        || Array.isArray(res.legacy_current_metrics)
        || (res.relationship_counts && typeof res.relationship_counts === 'object')
      )) {
        sawOverviewShape = true;
        if (!exchangeMatchesRequestedRange(ex.url, range)) {
          continue;
        }
        chosen = res;
        break;
      }
    }
    if (!chosen) {
      if (sawOverviewShape) {
        return { ok: false, reason: 'range_mismatch: No accountOverviewDailyQuery exchange matched requested range ' + range + '.' };
      }
      return { ok: false, reason: 'schema_drift: Missing viewer_v2.user_results.result in accountOverviewDailyQuery.' };
    }

    const currAgg = aggregateEngagementRows(chosen.current_time_series);
    const currLegacy = sumLegacyMediaMetrics(chosen.legacy_current_metrics);
    const prevAgg = aggregateEngagementRows(chosen.previous_totals);
    const prevLegacy = sumLegacyMediaMetrics(chosen.legacy_previous_metrics);

    const followersCount = toSafeInt(chosen.relationship_counts && chosen.relationship_counts.followers);
    const verifiedFollowerCount = toSafeInt(chosen.verified_follower_count);
    const activeFollowers = toSafeInt(
      (chosen.realtime_active_followers && chosen.realtime_active_followers.active_count)
      ?? (chosen.author_follower_metrics && chosen.author_follower_metrics.active_followers)
    );
    const activeVerifiedFollowers = toSafeInt(chosen.author_follower_metrics && chosen.author_follower_metrics.active_verified_followers);

    const metrics = Object.assign({}, currAgg.metrics, {
      videoViews: currLegacy.videoViews,
      mediaViews: currLegacy.mediaViews,
      followersCount,
      verifiedFollowerCount,
      activeFollowers,
      activeVerifiedFollowers
    });
    const previousMetrics = Object.assign({}, prevAgg.metrics, {
      videoViews: prevLegacy.videoViews,
      mediaViews: prevLegacy.mediaViews
    });

    return {
      ok: true,
      inspectedCount: currAgg.dailySeries.length || 1,
      output: {
        range,
        source: 'graphql',
        metrics,
        previousMetrics,
        dailySeries: currAgg.dailySeries
      }
    };
  }

  if (mode === 'project_dom') {
    const dom = envelope.payload || {};
    if (dom.onAnalyticsPath !== true) {
      return { ok: false, reason: 'not_on_x_analytics_page' };
    }
    if (dom.hasPaywall === true) {
      return { ok: false, reason: 'x_analytics_premium_required' };
    }
    const rawText = String(dom.pageText || '');
    const cleaned = rawText
      .replace(/(?:\b0\s+1\s+2\s+3\s+4\s+5\s+6\s+7\s+8\s+9\b\s*)+/g, ' ')
      .replace(/\s+/g, ' ')
      .trim();

    const impressions = extractOdometerCleanedMetric(cleaned, /\bImpressions\b/);
    const engagementRatePercent = extractPercentMetric(cleaned, /\bEngagement rate\b/);
    const engagements = extractOdometerCleanedMetric(cleaned, /\bEngagements\b/);
    const profileVisits = extractOdometerCleanedMetric(cleaned, /\bProfile visits\b/);
    const replies = extractOdometerCleanedMetric(cleaned, /\bReplies\b/);
    const likes = extractOdometerCleanedMetric(cleaned, /\bLikes\b/);
    const reposts = extractOdometerCleanedMetric(cleaned, /\bReposts\b/);
    const bookmarks = extractOdometerCleanedMetric(cleaned, /\bBookmarks\b/);
    const shares = extractOdometerCleanedMetric(cleaned, /\bShares\b/);
    const follows = extractOdometerCleanedMetric(cleaned, /\bNew follows\b/);

    const metrics = {};
    if (impressions !== null) metrics.impressions = impressions;
    if (engagements !== null) metrics.engagements = engagements;
    if (engagementRatePercent !== null) metrics.engagementRatePercent = engagementRatePercent;
    if (profileVisits !== null) metrics.profileVisits = profileVisits;
    if (replies !== null) metrics.replies = replies;
    if (likes !== null) metrics.likes = likes;
    if (reposts !== null) metrics.reposts = reposts;
    if (bookmarks !== null) metrics.bookmarks = bookmarks;
    if (shares !== null) metrics.shares = shares;
    if (follows !== null) metrics.follows = follows;

    const metricCount = Object.keys(metrics).length;
    if (metricCount === 0) {
      return { ok: false, reason: 'x_analytics_metrics_unavailable' };
    }

    return {
      ok: true,
      inspectedCount: metricCount,
      output: {
        range,
        source: 'dom',
        metrics,
        previousMetrics: null,
        dailySeries: []
      }
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
