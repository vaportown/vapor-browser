function toIntOrNull(v) {
  if (v === null || v === undefined || typeof v === 'boolean') return null;
  if (typeof v === 'string' && v.trim() === '') return null;
  const n = Number(v);
  return Number.isFinite(n) ? Math.floor(n) : null;
}
const SORT_MAP = {
  recent: 'RECENTLY_ADDED',
  first_name: 'FIRSTNAME_LASTNAME',
  last_name: 'LASTNAME_FIRSTNAME'
};
export function transform(envelope) {
  if (!envelope) return { ok: false, reason: 'missing_envelope' };
  const params = envelope.params || {};
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 25, 100));
  const sortKey = String(params.sort || 'recent').trim().toLowerCase();
  const sortType = SORT_MAP[sortKey];
  if (!sortType) {
    return { ok: false, reason: 'sort must be recent, first_name, or last_name.' };
  }
  const rawCursor = String(params.cursor == null ? '0' : params.cursor).trim();
  if (!/^[0-9]{1,7}$/.test(rawCursor)) {
    return { ok: false, reason: 'cursor must be a non-negative integer offset.' };
  }
  const start = parseInt(rawCursor, 10);
  const query = String(params.query || '').trim();

  if (envelope.mode === 'build_fetch') {
    let path = '/voyager/api/relationships/dash/connections?decorationId=com.linkedin.voyager.dash.deco.web.mynetwork.ConnectionListWithProfile-16'
      + '&count=' + maxItems
      + '&start=' + start
      + '&q=search'
      + '&sortType=' + sortType;
    if (query) {
      path += '&keyword=' + encodeURIComponent(query);
    }
    return {
      ok: true,
      path,
      method: 'GET',
      headers: {
        'accept': 'application/vnd.linkedin.normalized+json+2.1',
        'x-restli-protocol-version': '2.0.0'
      }
    };
  }

  if (envelope.mode === 'project_network') {
    const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
    let sawValid = false;
    let sawExpectedElements = false;
    let rawElementCount = 0;
    let pagingTotal = null;
    let pagingCount = null;
    const items = [];
    const seen = new Set();

    for (const ex of exchanges) {
      if (!ex || Number(ex.status) !== 200 || !ex.body || typeof ex.body !== 'object') continue;
      const body = ex.body;
      const starElements = body.data && Array.isArray(body.data['*elements']) ? body.data['*elements'] : null;
      const included = Array.isArray(body.included) ? body.included : null;
      if (!starElements || !included) continue;
      sawValid = true;
      rawElementCount += starElements.length;
      if (starElements.length > 0) sawExpectedElements = true;
      const paging = body.data && body.data.paging;
      if (paging && typeof paging === 'object') {
        const tot = toIntOrNull(paging.total);
        if (tot !== null && tot >= 0) pagingTotal = tot;
        const cnt = toIntOrNull(paging.count);
        if (cnt !== null && cnt > 0) pagingCount = cnt;
      }

      const profilesByUrn = {};
      const connectionsByUrn = {};
      for (const inc of included) {
        if (!inc || typeof inc !== 'object') continue;
        const t = String(inc.$type || '');
        const urn = String(inc.entityUrn || '');
        if (!urn) continue;
        if (t.includes('identity.profile.Profile')) profilesByUrn[urn] = inc;
        else if (t.includes('relationships.Connection')) connectionsByUrn[urn] = inc;
      }

      for (const connUrn of starElements) {
        const conn = connectionsByUrn[String(connUrn || '')];
        if (!conn) continue;
        const profUrn = String(conn['*connectedMemberResolutionResult'] || conn.connectedMember || '');
        const prof = profilesByUrn[profUrn];
        if (!prof) continue;
        const handle = String(prof.publicIdentifier || '').trim();
        const pidMatch = profUrn.match(/:([A-Za-z0-9_-]+)$/);
        const profileId = pidMatch ? pidMatch[1] : '';
        const key = profileId || handle;
        if (!key || seen.has(key)) continue;
        seen.add(key);
        const name = [String(prof.firstName || '').trim(), String(prof.lastName || '').trim()].filter(Boolean).join(' ') || handle;
        items.push({
          id: String(conn.entityUrn || key),
          profileId,
          handle,
          name,
          headline: String(prof.headline || '').trim(),
          profileUrl: handle ? ('https://www.linkedin.com/in/' + encodeURIComponent(handle) + '/') : '',
          connectedAtMs: toIntOrNull(conn.createdAt)
        });
      }
    }

    if (!sawValid || (sawExpectedElements && items.length === 0)) {
      return { ok: false, reason: 'linkedin_connections_schema_drift' };
    }
    const clipped = items.slice(0, maxItems);
    const consumed = items.length > maxItems ? maxItems : rawElementCount;
    const effectivePageSize = pagingCount ? Math.min(pagingCount, maxItems) : maxItems;
    const hasMore = pagingTotal !== null
      ? (consumed > 0 && (start + consumed) < pagingTotal)
      : (rawElementCount > 0 && rawElementCount >= effectivePageSize);
    return {
      ok: true,
      inspectedCount: clipped.length,
      output: {
        sort: sortKey,
        query,
        items: clipped,
        nextCursor: hasMore ? String(start + consumed) : null,
        hasMore
      }
    };
  }

  if (envelope.mode === 'project_dom') {
    const raw = envelope.payload || {};
    if (raw.pageMatches !== true) {
      return { ok: false, reason: 'Active LinkedIn tab is not on the connections page.' };
    }
    if (raw.containerFound !== true || !Array.isArray(raw.items)) {
      return { ok: false, reason: 'linkedin_connections_dom_unavailable' };
    }
    if (start > 0) {
      return { ok: false, reason: 'Cursor pagination requires LinkedIn Voyager REST; DOM fallback only supports offset 0.' };
    }
    const rawItems = raw.items;
    let items = rawItems.map((it) => ({
      id: String((it && it.id) || ''),
      profileId: String((it && it.profileId) || ''),
      handle: String((it && it.handle) || '').trim(),
      name: String((it && it.name) || '').trim(),
      headline: String((it && it.headline) || '').trim(),
      profileUrl: String((it && it.profileUrl) || ''),
      connectedAtMs: null,
      connectedLabel: String((it && it.connectedLabel) || '')
    })).filter((it) => it.handle || it.name);
    if (rawItems.length && !items.length) {
      return { ok: false, reason: 'linkedin_connections_dom_unavailable' };
    }
    if (query) {
      const q = query.toLowerCase();
      items = items.filter((it) => (it.name + ' ' + it.headline + ' ' + it.handle).toLowerCase().includes(q));
    }
    items = items.slice(0, maxItems);
    return {
      ok: true,
      inspectedCount: items.length,
      output: {
        sort: sortKey,
        query,
        items,
        nextCursor: null,
        hasMore: false
      }
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
