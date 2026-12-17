function parseCompactInt(raw) {
  if (raw === null || raw === undefined || raw === '') return null;
  const s = String(raw).replace(/,/g, '').trim();
  const m = s.match(/^([0-9]+(?:\.[0-9]+)?)\s*([KkMm])?$/);
  if (!m) return null;
  const n = parseFloat(m[1]);
  if (!Number.isFinite(n)) return null;
  const suf = (m[2] || '').toLowerCase();
  if (suf === 'k') return Math.round(n * 1000);
  if (suf === 'm') return Math.round(n * 1000000);
  return Math.round(n);
}
export function transform(envelope) {
  if (!envelope || envelope.mode !== 'project_dom') {
    return { ok: false, reason: 'unsupported_mode' };
  }
  const params = envelope.params || {};
  const companyId = String(params.companyId || '').trim();
  if (!/^[0-9]{1,20}$/.test(companyId)) {
    return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
  }
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 100));
  const raw = envelope.payload || {};
  if (raw.pageMatches !== true) {
    return { ok: false, reason: 'Active LinkedIn tab is not on the requested company page posts view.' };
  }
  if (raw.containerFound !== true || !Array.isArray(raw.items)) {
    return { ok: false, reason: 'linkedin_company_posts_dom_unavailable' };
  }
  const rawItems = raw.items;
  const items = rawItems
    .filter((it) => it && typeof it.postUrn === 'string' && /^urn:li:(?:activity|ugcPost|share):[0-9]{5,24}$/.test(it.postUrn.trim()))
    .map((it) => {
      const postUrn = it.postUrn.trim();
      return {
        id: postUrn,
        postUrn,
        companyId,
        url: String(it.url || ('https://www.linkedin.com/feed/update/' + postUrn + '/')),
        text: String(it.text || '').trim(),
        relativeTime: String(it.relativeTime || '').trim(),
        metrics: {
          impressions: parseCompactInt(it.impressions),
          reactions: parseCompactInt(it.reactions),
          comments: parseCompactInt(it.comments),
          reposts: parseCompactInt(it.reposts)
        }
      };
    })
    .slice(0, maxItems);
  if (rawItems.length && !items.length) {
    return { ok: false, reason: 'linkedin_company_posts_dom_unavailable' };
  }
  return {
    ok: true,
    inspectedCount: items.length,
    output: { companyId, items }
  };
}
