function normalizeConvId(raw) {
  const s = String(raw || '').trim();
  if (!s) return '';
  if (/^g[0-9]{1,32}$/.test(s)) return s;
  const dash = s.replace(/:/g, '-');
  if (/^[0-9]{1,32}-[0-9]{1,32}$/.test(dash)) return dash;
  if (/^[0-9]{1,32}$/.test(dash)) return dash;
  return '';
}
function normalizeHandle(raw) {
  let s = String(raw || '').trim();
  if (!s) return '';
  s = s.replace(/^https?:\/\/(?:www\.)?(?:x|twitter)\.com\//i, '');
  s = s.replace(/^@+/, '');
  s = s.split(/[/?#]/)[0] || '';
  return /^[A-Za-z0-9_]{1,30}$/.test(s) ? s : '';
}
function parseTsMs(raw) {
  const n = Number(raw);
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : null;
}
function mapRestUser(u) {
  if (!u || typeof u !== 'object') return null;
  const id = String(u.id_str || u.id || '').trim();
  if (!id) return null;
  return {
    id,
    handle: String(u.screen_name || '').trim(),
    name: String(u.name || '').trim(),
    verified: Boolean(u.verified || u.is_blue_verified)
  };
}export function transform(envelope) {
  if (!envelope || envelope.mode !== 'project_dom') {
    return { ok: false, reason: 'unsupported_mode' };
  }
  const params = envelope.params || {};
  const cid = normalizeConvId(params.conversationId);
  if (!cid) {
    return { ok: false, reason: 'Invalid conversationId format.' };
  }
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 25, 100));
  const sourceParam = String(params.source || 'auto').trim().toLowerCase();
  if (!['auto', 'rest', 'xchat'].includes(sourceParam)) {
    return { ok: false, reason: 'source must be auto, rest, or xchat.' };
  }

  const raw = envelope.payload || {};
  const xchatPinLocked = raw.xchatPinLocked === true;
  const isGroup = cid.startsWith('g');

  const ct = raw.rest && raw.rest.conversation_timeline;
  if (sourceParam !== 'xchat' && !isGroup && ct && typeof ct === 'object' && Array.isArray(ct.entries)) {
    const usersById = {};
    if (ct.users && typeof ct.users === 'object') {
      for (const k of Object.keys(ct.users)) {
        const u = mapRestUser(ct.users[k]);
        if (u) usersById[u.id] = u;
      }
    }
    const messages = [];
    for (const entry of ct.entries) {
      const msg = entry && entry.message;
      const md = msg && msg.message_data;
      if (!msg || !md) continue;
      const senderId = String(md.sender_id || '').trim();
      const sender = usersById[senderId];
      messages.push({
        id: String(md.id || msg.id || '').trim(),
        text: String(md.text || ''),
        senderId,
        senderHandle: sender ? sender.handle : '',
        senderName: sender ? sender.name : '',
        timestampMs: parseTsMs(md.time || msg.time),
        edited: Number(md.edit_count || 0) > 0
      });
    }
    messages.sort((a, b) => (a.timestampMs || 0) - (b.timestampMs || 0));
    if (messages.length > 0 || sourceParam === 'rest' || (!raw.xchat && !xchatPinLocked)) {
      const clipped = messages.slice(-maxItems);
      return {
        ok: true,
        inspectedCount: clipped.length,
        output: {
          conversationId: cid,
          status: String(ct.status || 'UNKNOWN'),
          source: 'rest',
          participants: Object.values(usersById),
          messages: clipped
        }
      };
    }
  }

  if (sourceParam !== 'rest') {
    if (xchatPinLocked) {
      return {
        ok: false,
        reason: 'xchat_pin_locked: Unlock your X Chat PIN in a visible Vapor Browser window first.'
      };
    }
    if (raw.xchat && raw.xchat.containerFound === true) {
      if (raw.xchat.pageMatchesConversation !== true) {
        return {
          ok: false,
          reason: 'Active X Chat tab does not match the requested conversationId.'
        };
      }
      const rawMsgs = Array.isArray(raw.xchat.messages) ? raw.xchat.messages : [];
      const clipped = rawMsgs.slice(-maxItems).map((m) => ({
        id: String((m && m.id) || ''),
        text: String((m && m.text) || ''),
        timestampLabel: String((m && m.timestampLabel) || '')
      }));
      return {
        ok: true,
        inspectedCount: clipped.length,
        output: {
          conversationId: cid,
          status: 'XCHAT_DOM',
          source: 'xchat',
          headerName: String(raw.xchat.headerName || ''),
          headerHandle: String(raw.xchat.headerHandle || ''),
          participants: [],
          messages: clipped
        }
      };
    }
  }

  return { ok: false, reason: 'x_dm_thread_unavailable' };
}
