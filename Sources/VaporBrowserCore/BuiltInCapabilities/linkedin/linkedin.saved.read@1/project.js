export function transform(envelope) {
  if (!envelope || envelope.mode !== 'project_dom') {
    return { ok: false, reason: 'unsupported_mode' };
  }
  const params = envelope.params || {};
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 100));
  const raw = envelope.payload || {};
  if (raw.pageMatches !== true) {
    return { ok: false, reason: 'Active LinkedIn tab is not on /my-items/saved-posts/.' };
  }
  if (raw.containerFound !== true || !Array.isArray(raw.items)) {
    return { ok: false, reason: 'linkedin_saved_dom_unavailable' };
  }
  const rawItems = raw.items;
  const items = rawItems
    .map((it) => ({
      id: String((it && (it.postUrn || it.id || it.url)) || '').trim(),
      postUrn: String((it && it.postUrn) || '').trim(),
      kind: (it && it.kind === 'article') ? 'article' : 'post',
      url: String((it && it.url) || '').trim(),
      authorName: String((it && it.authorName) || '').trim(),
      authorHandle: String((it && it.authorHandle) || '').trim(),
      authorHeadline: String((it && it.authorHeadline) || '').trim(),
      connectionDegree: String((it && it.connectionDegree) || '').trim(),
      relativeTime: String((it && it.relativeTime) || '').trim(),
      text: String((it && it.text) || '').trim()
    }))
    .filter((it) => it.id && (it.text || it.authorName || it.postUrn))
    .slice(0, maxItems);
  if (rawItems.length && !items.length) {
    return { ok: false, reason: 'linkedin_saved_dom_unavailable' };
  }
  return {
    ok: true,
    inspectedCount: items.length,
    output: { items }
  };
}
