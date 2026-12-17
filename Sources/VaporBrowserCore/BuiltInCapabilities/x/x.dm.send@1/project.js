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
  if (!envelope) {
    return { ok: false, reason: 'missing_envelope' };
  }
  const params = envelope.params || {};
  const text = String(params.text || '').trim();

  if (envelope.mode === 'verify_preflight') {
    if (!text) {
      return { ok: false, reason: 'Direct message text must not be empty.' };
    }
    if (text.length > 10000) {
      return { ok: false, reason: 'Direct message text exceeds the 10,000-character limit.' };
    }
    const convRaw = String(params.conversationId || '').trim();
    const handleRaw = String(params.recipientHandle || '').trim();
    const idRaw = String(params.recipientId || '').trim();
    const targets = [convRaw, handleRaw, idRaw].filter(Boolean);
    if (targets.length !== 1) {
      return { ok: false, reason: 'Provide exactly one of conversationId, recipientHandle, or recipientId.' };
    }

    const dom = (envelope.payload && envelope.payload.dom) || {};
    if (dom.xchatPinLocked === true) {
      return {
        ok: false,
        reason: 'X Chat is locked behind a PIN. Open https://x.com/i/chat in Vapor Browser, run show to unlock your PIN, then retry.'
      };
    }

    if (convRaw) {
      if (convRaw.includes(':')) {
        return { ok: false, reason: 'Use dash-separated conversationId format (for example 100000001-200000002) instead of colons.' };
      }
      const cid = normalizeConvId(convRaw);
      if (!cid) {
        return { ok: false, reason: 'Invalid conversationId format.' };
      }
      if (dom.pageMatchesConversation !== true) {
        return { ok: false, reason: 'Active X Chat tab does not match the requested conversationId.' };
      }
      if (dom.readOnly === true) {
        return { ok: false, reason: 'Target X direct message conversation is read-only.' };
      }
      if (dom.composerFound !== true || dom.composerDisabled === true) {
        return { ok: false, reason: 'X Chat message composer is not ready or is disabled in this conversation.' };
      }
      const display = String(dom.restParticipant || '').trim()
        || (dom.headerHandle ? '@' + dom.headerHandle + (dom.headerName ? ' (' + dom.headerName + ')' : '') : '')
        || String(dom.headerName || cid).trim();
      return {
        ok: true,
        resolved: {
          needsComposeNavigate: 'false',
          conversationId: cid
        },
        summaryDetail: 'DM to ' + display
      };
    }

    if (handleRaw) {
      const cleanHandle = normalizeHandle(handleRaw);
      if (!cleanHandle) {
        return { ok: false, reason: 'Invalid recipientHandle format.' };
      }
      if (dom.xchatMounted !== true) {
        return {
          ok: false,
          reason: 'X Chat is not mounted on this tab. Open https://x.com/i/chat or omit --tab so Vapor Browser can verify X Chat PIN status.'
        };
      }
      const resolvedId = String(dom.resolvedRecipientId || '').trim();
      if (!/^[0-9]{1,32}$/.test(resolvedId)) {
        return { ok: false, reason: 'Could not resolve X user @' + cleanHandle + ' via DM permissions.' };
      }
      if (dom.canDm !== true) {
        return { ok: false, reason: 'Recipient @' + (dom.recipientHandle || cleanHandle) + ' does not accept direct messages from this viewer.' };
      }
      const finalHandle = String(dom.recipientHandle || cleanHandle).trim();
      const finalName = String(dom.recipientName || '').trim();
      return {
        ok: true,
        resolved: {
          resolvedRecipientId: resolvedId,
          needsComposeNavigate: 'true',
          recipientHandle: finalHandle
        },
        summaryDetail: 'DM to @' + finalHandle + (finalName ? ' (' + finalName + ')' : '')
      };
    }

    // recipientId path
    if (!/^[0-9]{1,32}$/.test(idRaw)) {
      return { ok: false, reason: 'recipientId must be a numeric X user ID.' };
    }
    let recipientUrlMatches = dom.urlHasRecipient === true;
    if (typeof dom.urlPathname === 'string') {
      let decodedPath = dom.urlPathname;
      try { decodedPath = decodeURIComponent(decodedPath); } catch (_) {}
      const myId = String(dom.viewerUserId || '').trim();
      recipientUrlMatches = false;
      const chatMatch = decodedPath.match(/\/i\/chat\/([^/?#]+)/);
      if (chatMatch && chatMatch[1]) {
        const pair = chatMatch[1].replace(/:/g, '-');
        if (/^[0-9]{1,32}-[0-9]{1,32}$/.test(pair)) {
          const parts = pair.split('-');
          const a = parts[0];
          const b = parts[1];
          if (myId) {
            recipientUrlMatches = (idRaw === myId)
              ? (a === myId && b === myId)
              : ((a === myId && b === idRaw) || (b === myId && a === idRaw));
          } else {
            recipientUrlMatches = (a === idRaw || b === idRaw);
          }
        }
      } else if (/^\/messages\/compose\/?$/.test(decodedPath)) {
        const q = String(dom.urlSearch || '').replace(/^\?/, '');
        for (const kv of q.split('&')) {
          const idx = kv.indexOf('=');
          const k = idx >= 0 ? kv.slice(0, idx) : kv;
          const v = idx >= 0 ? kv.slice(idx + 1) : '';
          let dk = k;
          let dv = v;
          try { dk = decodeURIComponent(k.replace(/\+/g, ' ')); } catch (_) {}
          try { dv = decodeURIComponent(v.replace(/\+/g, ' ')); } catch (_) {}
          if (dk === 'recipient_id' && dv === idRaw) {
            recipientUrlMatches = true;
            break;
          }
        }
      }
    }
    if (!recipientUrlMatches) {
      return { ok: false, reason: 'Active X Chat tab does not match the requested recipientId.' };
    }
    if (dom.canDm !== true) {
      return { ok: false, reason: 'Recipient ' + idRaw + ' does not accept direct messages from this viewer.' };
    }
    if (dom.composerFound !== true || dom.composerDisabled === true) {
      return { ok: false, reason: 'X Chat message composer is not ready for recipient ' + idRaw + '.' };
    }
    const finalHandle = String(dom.recipientHandle || '').trim();
    const finalName = String(dom.recipientName || '').trim();
    const display = finalHandle
      ? '@' + finalHandle + (finalName ? ' (' + finalName + ')' : '')
      : (finalName || idRaw);
    return {
      ok: true,
      resolved: {
        needsComposeNavigate: 'false',
        resolvedRecipientId: idRaw
      },
      summaryDetail: 'DM to ' + display
    };
  }

  if (envelope.mode === 'verify_readback') {
    const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
    const errorAlert = String(dom.errorAlert || '').trim();
    const messageFound = dom.messageFound === true;
    const composerPresent = dom.composerPresent === true;
    const composerCleared = composerPresent && dom.composerCleared === true;
    const confirmedMessage = messageFound && (!composerPresent || composerCleared);
    const positive = confirmedMessage || composerCleared;

    if (errorAlert) {
      if (positive) {
        return {
          status: 'unknown',
          output: null,
          reason: 'X Chat reported an error while positive send signals were also observed: ' + errorAlert
        };
      }
      if (/^Message failed to send[.!]?$/i.test(errorAlert)) {
        return { status: 'absent', output: null, reason: 'X Chat rejected the direct message: ' + errorAlert };
      }
      return { status: 'unknown', output: null, reason: 'X Chat could not confirm delivery. ' + errorAlert };
    }
    if (confirmedMessage) {
      return {
        status: 'applied',
        output: {
          sent: true,
          conversationId: String(dom.conversationId || params.conversationId || ''),
          messageId: String(dom.lastMessageId || ''),
          url: String(dom.url || '')
        }
      };
    }
    if (messageFound && composerPresent && !composerCleared) {
      return {
        status: 'unknown',
        output: null,
        reason: 'Matching message text was seen in the thread, but the composer did not clear after sending.'
      };
    }
    return {
      status: 'unknown',
      output: null,
      reason: composerCleared
        ? 'Composer cleared after sending, but the new message bubble was not yet visible in readback.'
        : 'Could not verify whether the X direct message was delivered.'
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
