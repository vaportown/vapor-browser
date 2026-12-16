function parseCompactInt(raw) {
  const s = String(raw || '').replace(/,/g, '').trim();
  const m = s.match(/^([0-9]+(?:\.[0-9]+)?)\s*([KkMmBb])?$/);
  if (!m) return null;
  const n = parseFloat(m[1]);
  if (!Number.isFinite(n)) return null;
  const suf = (m[2] || '').toLowerCase();
  if (suf === 'k') return Math.round(n * 1000);
  if (suf === 'm') return Math.round(n * 1000000);
  if (suf === 'b') return Math.round(n * 1000000000);
  return Math.round(n);
}
function matchCountBeforeLabel(text, labelPattern) {
  const re = new RegExp('(?:^|[^0-9A-Za-z.,])([0-9][0-9,]*(?:\\.[0-9]+)?(?:\\s*[KkMmBb]\\b)?)(?!\\s*%)\\s+' + labelPattern + '\\b', 'i');
  const m = String(text || '').match(re);
  return m ? parseCompactInt(m[1]) : null;
}
function matchCountAfterLabel(text, labelPattern) {
  const re = new RegExp('\\b' + labelPattern + '\\b(?:\\s+[+-]?[0-9]+(?:\\.[0-9]+)?%)?\\s+([0-9][0-9,]*(?:\\.[0-9]+)?(?:\\s*[KkMmBb]\\b)?)(?!\\s*%)(?=$|[^0-9A-Za-z.,%])', 'i');
  const m = String(text || '').match(re);
  return m ? parseCompactInt(m[1]) : null;
}
function extractDateRange(text) {
  const m = String(text || '').match(/([A-Z][a-z]{2}\s+\d{1,2},\s+\d{4}\s*[-–]\s*[A-Z][a-z]{2}\s+\d{1,2},\s+\d{4})/)
    || String(text || '').match(/\b(7 days|14 days|28 days|30 days|90 days|365 days)\b/i);
  return m ? m[1] : null;
}
function extractDemographics(text) {
  const raw = String(text || '');
  const idx = raw.search(/\b(?:Visitor|Follower|Top)\s+demographics\b/i);
  if (idx < 0) return [];
  const slice = raw.slice(idx).replace(/^(?:Visitor|Follower|Top)\s+demographics\s*/i, '');
  const out = [];
  const re = /([A-Z][A-Za-z0-9 &\/,.-]{1,60}?)\s+([0-9][0-9,]*)\s*\(([0-9]+(?:\.[0-9]+)?%)\)/g;
  let m;
  const seen = new Set();
  while ((m = re.exec(slice)) !== null && out.length < 15) {
    const label = m[1].replace(/^(?:Job function|Location|Seniority|Industry|Company size|Title)\s+/i, '').trim();
    const count = parseCompactInt(m[2]);
    if (!label || count === null || seen.has(label.toLowerCase())) continue;
    seen.add(label.toLowerCase());
    out.push({ label, count, share: m[3] });
  }
  return out;
}
export function transform(envelope) {
  if (!envelope || envelope.mode !== 'project_dom') {
    return { ok: false, reason: 'unsupported_mode' };
  }
  const params = envelope.params || {};
  const rawCompany = String(params.companyId || '').trim();
  if (rawCompany && !/^[0-9]{1,20}$/.test(rawCompany)) {
    return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
  }
  const tab = String(params.tab || 'overview').trim().toLowerCase();
  if (!['overview', 'content', 'audience', 'visitors', 'followers'].includes(tab)) {
    return { ok: false, reason: 'tab must be overview, content, audience, visitors, or followers.' };
  }
  if (!rawCompany && tab === 'visitors') {
    return { ok: false, reason: 'tab visitors is only available for company page analytics; pass companyId.' };
  }
  const raw = envelope.payload || {};
  if (raw.pageMatches !== true) {
    return { ok: false, reason: 'Active LinkedIn tab does not match the requested analytics view.' };
  }
  if (raw.containerFound !== true) {
    return { ok: false, reason: 'linkedin_analytics_dom_unavailable' };
  }
  const text = String(raw.mainText || '');
  const scope = rawCompany ? ('company:' + rawCompany) : 'personal';
  const dateRange = extractDateRange(text);
  let metrics = {};
  let demographics = [];

  if (!rawCompany) {
    if (tab === 'overview') {
      metrics = {
        postImpressions: matchCountBeforeLabel(text, 'Post impressions'),
        totalFollowers: matchCountBeforeLabel(text, 'Total followers'),
        profileViewers: matchCountBeforeLabel(text, 'Profile viewers'),
        searchAppearances: matchCountBeforeLabel(text, 'Search appearances')
      };
    } else if (tab === 'content') {
      metrics = {
        impressions: matchCountBeforeLabel(text, 'Impressions'),
        socialEngagements: matchCountBeforeLabel(text, 'Social engagements'),
        reactions: matchCountAfterLabel(text, 'Reactions'),
        comments: matchCountAfterLabel(text, 'Comments'),
        reposts: matchCountAfterLabel(text, 'Reposts'),
        saves: matchCountAfterLabel(text, 'Saves'),
        sends: matchCountAfterLabel(text, 'Sends on LinkedIn')
      };
    } else {
      metrics = {
        totalFollowers: matchCountBeforeLabel(text, 'Total followers')
      };
      demographics = extractDemographics(text);
    }
  } else {
    if (tab === 'visitors') {
      metrics = {
        pageViews: matchCountBeforeLabel(text, 'Page views'),
        uniqueVisitors: matchCountBeforeLabel(text, 'Unique visitors'),
        customButtonClicks: matchCountBeforeLabel(text, 'Custom button clicks'),
        desktopViews: matchCountAfterLabel(text, 'Desktop'),
        mobileViews: matchCountAfterLabel(text, 'Mobile')
      };
      demographics = extractDemographics(text);
    } else if (tab === 'followers' || tab === 'audience') {
      metrics = {
        totalFollowers: matchCountBeforeLabel(text, 'Total followers'),
        newFollowers30d: matchCountBeforeLabel(text, 'New followers'),
        organicFollowers: matchCountAfterLabel(text, 'Organic'),
        sponsoredFollowers: matchCountAfterLabel(text, 'Sponsored')
      };
      demographics = extractDemographics(text);
    } else {
      metrics = {
        impressions: matchCountBeforeLabel(text, 'Impressions'),
        reactions: matchCountBeforeLabel(text, 'Reactions'),
        comments: matchCountBeforeLabel(text, 'Comments'),
        reposts: matchCountBeforeLabel(text, 'Reposts')
      };
    }
  }

  const nonNullCount = Object.values(metrics).filter((v) => v !== null).length;
  if (nonNullCount === 0) {
    return { ok: false, reason: 'linkedin_analytics_schema_drift' };
  }
  const output = {
    scope,
    companyId: rawCompany || null,
    tab,
    dateRange,
    metrics,
    url: String(raw.url || '')
  };
  if (demographics.length > 0) output.demographics = demographics;
  return { ok: true, inspectedCount: nonNullCount, output };
}
