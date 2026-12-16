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
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 50));
  const tab = String(params.tab || 'trusted').trim().toLowerCase();
  const sourceParam = String(params.source || 'auto').trim().toLowerCase();
  if (!['trusted', 'requests', 'all'].includes(tab)) {
    return { ok: false, reason: 'tab must be trusted, requests, or all.' };
  }
  if (!['auto', 'rest', 'xchat'].includes(sourceParam)) {
    return { ok: false, reason: 'source must be auto, rest, or xchat.' };
  }

  const raw = envelope.payload || {};
  const xchatPinLocked = raw.xchatPinLocked === true;
  if (sourceParam === 'xchat' && xchatPinLocked) {
    return {
      ok: false,
      reason: 'xchat_pin_locked: Unlock your X Chat PIN in a visible Vapor Browser window first.'
    };
  }

  const byId = new Map();
  let sawRest = false;
  let sawXChat = false;

  const state = raw.rest && raw.rest.inbox_initial_state;
  if (sourceParam !== 'xchat' && state && typeof state === 'object' && state.conversations && typeof state.conversations === 'object') {
    sawRest = true;
    const usersById = {};
    if (state.users && typeof state.users === 'object') {
      for (const k of Object.keys(state.users)) {
        const mapped = mapRestUser(state.users[k]);
        if (mapped) usersById[mapped.id] = mapped;
      }
    }
    const latestMsgByConv = {};
    const entries = Array.isArray(state.entries) ? state.entries : [];
    for (const entry of entries) {
      const msg = entry && entry.message;
      const md = msg && msg.message_data;
      if (!msg || !md) continue;
      const cid = normalizeConvId(msg.conversation_id);
      if (!cid) continue;
      const ts = parseTsMs(md.time || msg.time) || 0;
      const prev = latestMsgByConv[cid];
      if (!prev || ts >= (prev.timestampMs || 0)) {
        const senderId = String(md.sender_id || '').trim();
        const sender = usersById[senderId];
        latestMsgByConv[cid] = {
          id: String(md.id || msg.id || '').trim(),
          text: String(md.text || ''),
          senderId,
          senderHandle: sender ? sender.handle : '',
          timestampMs: parseTsMs(md.time || msg.time)
        };
      }
    }

    const convs = Object.values(state.conversations);
    convs.sort((a, b) => (parseTsMs(b && b.sort_timestamp) || 0) - (parseTsMs(a && a.sort_timestamp) || 0));
    for (const c of convs) {
      if (!c || typeof c !== 'object') continue;
      const cid = normalizeConvId(c.conversation_id);
      if (!cid) continue;
      const isTrusted = c.trusted !== false;
      if (tab === 'trusted' && !isTrusted) continue;
      if (tab === 'requests' && isTrusted) continue;
      const participants = [];
      const rawParts = Array.isArray(c.participants) ? c.participants : [];
      for (const p of rawParts) {
        const uid = String((p && p.user_id) || '').trim();
        if (!uid) continue;
        const u = usersById[uid];
        participants.push(u || { id: uid, handle: '', name: '', verified: false });
      }
      const sortEv = String(c.sort_event_id || '').trim();
      const lastReadEv = String(c.last_read_event_id || '').trim();
      let unread = false;
      if (sortEv && lastReadEv && /^[0-9]+$/.test(sortEv) && /^[0-9]+$/.test(lastReadEv)) {
        unread = sortEv.length !== lastReadEv.length
          ? sortEv.length > lastReadEv.length
          : sortEv > lastReadEv;
      } else if (sortEv && !lastReadEv) {
        unread = true;
      }
      const convType = String(c.type || (cid.startsWith('g') ? 'GROUP_DM' : 'ONE_TO_ONE'));
      const lastMessage = latestMsgByConv[cid] || null;
      const viewerUserId = String(raw.viewerUserId || '').trim();
      let displayName = String(c.name || '').trim();
      if (!displayName && participants.length > 0) {
        const other = (viewerUserId ? participants.find((p) => p.id !== viewerUserId) : null)
          || participants.find((p) => lastMessage && p.id === lastMessage.senderId)
          || participants[participants.length - 1];
        displayName = (other && (other.name || (other.handle ? '@' + other.handle : ''))) || cid;
      }
      byId.set(cid, {
        conversationId: cid,
        type: convType,
        name: displayName,
        participants,
        trusted: isTrusted,
        readOnly: Boolean(c.read_only),
        unread,
        lastActivityMs: parseTsMs(c.sort_timestamp),
        lastMessage,
        url: (isTrusted ? 'https://x.com/i/chat/' : 'https://x.com/i/chat/requests/') + encodeURIComponent(cid),
        source: 'rest'
      });
    }
  }

  if (sourceParam !== 'rest' && raw.xchatContainerFound === true) {
    sawXChat = true;
    const xchatTrusted = typeof raw.xchatIsRequests === 'boolean' ? !raw.xchatIsRequests : (tab !== 'requests');
    const xItems = Array.isArray(raw.xchatItems) ? raw.xchatItems : [];
    for (const item of xItems) {
      if (tab === 'trusted' && !xchatTrusted) continue;
      if (tab === 'requests' && xchatTrusted) continue;
      const cid = normalizeConvId(item && item.conversationId);
      if (!cid || byId.has(cid)) continue;
      const isGroup = cid.startsWith('g');
      byId.set(cid, {
        conversationId: cid,
        type: isGroup ? 'GROUP_DM' : 'ONE_TO_ONE',
        name: String((item && item.title) || cid),
        participants: [],
        trusted: xchatTrusted,
        readOnly: false,
        unread: Boolean(item && item.unread),
        lastActivityMs: null,
        lastMessage: {
          id: '',
          text: String((item && item.snippet) || ''),
          senderId: '',
          senderHandle: '',
          timestampMs: null,
          timeLabel: String((item && item.timeLabel) || '')
        },
        url: (xchatTrusted ? 'https://x.com/i/chat/' : 'https://x.com/i/chat/requests/') + encodeURIComponent(cid),
        source: 'xchat'
      });
    }
  }

  if (!sawRest && !sawXChat) {
    if (sourceParam !== 'rest' && xchatPinLocked) {
      return {
        ok: false,
        reason: 'xchat_pin_locked: Unlock your X Chat PIN in a visible Vapor Browser window first.'
      };
    }
    return { ok: false, reason: 'x_dm_inbox_unavailable' };
  }

  const restItems = [];
  const xchatOnlyItems = [];
  for (const item of byId.values()) {
    if (item.source === 'xchat') {
      xchatOnlyItems.push(item);
    } else {
      restItems.push(item);
    }
  }
  const reservedXChat = (restItems.length === 0)
    ? maxItems
    : (maxItems >= 2 ? Math.min(xchatOnlyItems.length, Math.max(1, Math.floor(maxItems / 3))) : 0);
  const keptRest = restItems.slice(0, Math.max(0, maxItems - reservedXChat));
  const keptXChat = xchatOnlyItems.slice(0, Math.max(0, maxItems - keptRest.length));
  const items = keptRest.concat(keptXChat).slice(0, maxItems);
  return {
    ok: true,
    inspectedCount: items.length,
    output: {
      xchatUnlocked: !xchatPinLocked,
      tab,
      items
    }
  };
}
