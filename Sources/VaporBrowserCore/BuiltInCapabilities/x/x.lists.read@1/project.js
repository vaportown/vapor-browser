function clampInt(raw, fallback, minVal, maxVal) {
  const n = Number(raw);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(minVal, Math.min(maxVal, Math.trunc(n)));
}

function parseCompactCount(raw) {
  if (typeof raw === 'number' && Number.isFinite(raw) && raw >= 0) return Math.round(raw);
  if (typeof raw !== 'string') return 0;
  const s = raw.trim().replace(/,/g, '');
  const m = s.match(/^(\d+(?:\.\d+)?)\s*([KkMmBb])?$/);
  if (!m) return 0;
  let val = Number(m[1]);
  const suf = (m[2] || '').toUpperCase();
  if (suf === 'K') val *= 1000;
  else if (suf === 'M') val *= 1000000;
  else if (suf === 'B') val *= 1000000000;
  return Math.round(val);
}

export function transform(envelope) {
  if (!envelope || envelope.mode !== 'project_dom') {
    return { ok: false, reason: 'unsupported_mode' };
  }
  const params = envelope.params || {};
  const scope = String(params.scope || 'all').trim().toLowerCase();
  if (!['all', 'owned'].includes(scope)) {
    return { ok: false, reason: 'scope must be all or owned.' };
  }
  const maxItems = clampInt(params.maxItems, 50, 1, 100);
  const dom = envelope.payload || {};
  if (dom.invalidHandle === true) {
    return { ok: false, reason: 'invalid_handle' };
  }
  const handle = String(dom.handle || '').trim();
  const requested = String(params.handle || '').trim()
    .replace(/^https?:\/\/(?:www\.)?(?:x|twitter)\.com\//i, '').replace(/^@+/, '').split(/[/?#]/)[0];
  if (requested && requested.toLowerCase() !== handle.toLowerCase()) {
    return { ok: false, reason: 'X lists response does not match the requested profile.' };
  }

  if (dom.restOk === true && Array.isArray(dom.restLists)) {
    const mapped = [];
    const seen = new Set();
    for (const row of dom.restLists) {
      if (!row || typeof row !== 'object') continue;
      const listId = String(row.id_str || '').trim();
      const name = String(row.name || '').trim();
      if (!listId || !name || seen.has(listId)) continue;
      seen.add(listId);
      mapped.push({
        listId,
        name,
        description: String(row.description || '').trim(),
        mode: row.mode === 'private' ? 'private' : 'public',
        memberCount: parseCompactCount(row.member_count),
        subscriberCount: parseCompactCount(row.subscriber_count),
        following: Boolean(row.following),
        ownerHandle: String(row.owner_handle || '').trim(),
        ownerName: String(row.owner_name || '').trim(),
        ownerId: String(row.owner_id || '').trim(),
        createdAt: String(row.created_at || '').trim(),
        url: 'https://x.com/i/lists/' + encodeURIComponent(listId)
      });
    }
    if (dom.restLists.length && !mapped.length) {
      return { ok: false, reason: 'x_lists_schema_drift' };
    }
    const items = mapped.slice(0, maxItems);
    const hasMore = mapped.length > items.length || Boolean(dom.nextCursor);
    return {
      ok: true,
      inspectedCount: items.length,
      output: {
        handle: handle || null,
        scope,
        source: 'rest',
        count: items.length,
        totalAvailable: mapped.length,
        hasMore,
        nextCursor: dom.nextCursor || null,
        items
      }
    };
  }

  if (dom.onListsPath === true && dom.domContainerFound === true) {
    if (scope === 'owned') {
      return { ok: false, reason: 'x_lists_owned_rest_unavailable' };
    }
    const cells = Array.isArray(dom.domCells) ? dom.domCells : [];
    const items = [];
    for (const cell of cells) {
      if (!cell || typeof cell !== 'object') continue;
      const lines = String(cell.text || '').split(/\n+/).map((s) => s.trim()).filter(Boolean);
      if (lines.length === 0) continue;
      const name = lines[0];
      const joined = lines.join(' ');
      const memMatch = joined.match(/(\d[\d.,]*[KkMmBb]?)\s+members?\b/i);
      const subMatch = joined.match(/(\d[\d.,]*[KkMmBb]?)\s+followers?\b/i);
      const href = String(cell.href || '');
      const idMatch = href.match(/\/i\/lists\/(\d+)/);
      const listId = idMatch ? idMatch[1] : '';
      items.push({
        listId: listId || null,
        name,
        description: '',
        mode: 'public',
        memberCount: memMatch ? parseCompactCount(memMatch[1]) : 0,
        subscriberCount: subMatch ? parseCompactCount(subMatch[1]) : 0,
        following: false,
        ownerHandle: handle || '',
        ownerName: '',
        ownerId: '',
        createdAt: '',
        url: listId ? ('https://x.com/i/lists/' + listId) : null
      });
      if (items.length >= maxItems) break;
    }
    if (items.length === 0 && dom.domEmptyState !== true) {
      return { ok: false, reason: 'x_lists_rest_unavailable_' + String(dom.restStatus || 0) };
    }
    return {
      ok: true,
      inspectedCount: items.length,
      output: {
        handle: handle || null,
        scope,
        source: 'dom',
        count: items.length,
        totalAvailable: items.length,
        hasMore: false,
        nextCursor: null,
        items
      }
    };
  }

  return { ok: false, reason: 'x_lists_unavailable' };
}
