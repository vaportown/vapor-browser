export function transform(envelope) {
  if (!envelope || envelope.mode !== 'project_dom') {
    return { ok: false, reason: 'unsupported_mode' };
  }
  const params = envelope.params || {};
  const direction = String(params.direction || 'received').trim().toLowerCase();
  if (direction !== 'received' && direction !== 'sent') {
    return { ok: false, reason: 'direction must be received or sent.' };
  }
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 25, 100));
  const raw = envelope.payload || {};
  if (raw.pageMatches !== true) {
    return { ok: false, reason: 'Active LinkedIn tab is not on the requested invitation manager view.' };
  }
  if (raw.containerFound !== true || !Array.isArray(raw.items)) {
    return { ok: false, reason: 'linkedin_invitations_dom_unavailable' };
  }
  const rawItems = raw.items;
  const items = rawItems.map((it) => ({
    invitationId: String((it && it.invitationId) || '').trim(),
    handle: String((it && it.handle) || '').trim(),
    name: String((it && it.name) || '').trim(),
    headline: String((it && it.headline) || '').trim(),
    profileUrl: String((it && it.profileUrl) || '').trim(),
    mutualConnections: String((it && it.mutualConnections) || '').trim(),
    direction
  })).filter((it) => it.invitationId || it.handle).slice(0, maxItems);
  if (rawItems.length && !items.length) {
    return { ok: false, reason: 'linkedin_invitations_dom_unavailable' };
  }
  return {
    ok: true,
    inspectedCount: items.length,
    output: { direction, items }
  };
}
