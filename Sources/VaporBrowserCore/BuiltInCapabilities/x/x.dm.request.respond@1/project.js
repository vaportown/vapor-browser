function normalizeConvId(raw) {
  const s = String(raw || '').trim();
  if (!s) return '';
  if (/^g[0-9]{1,32}$/.test(s)) return s;
  const dash = s.replace(/:/g, '-');
  if (/^[0-9]{1,32}-[0-9]{1,32}$/.test(dash)) return dash;
  if (/^[0-9]{1,32}$/.test(dash)) return dash;
  return '';
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== 'object') {
    return { ok: false, reason: 'invalid_envelope' };
  }
  const mode = envelope.mode;
  const params = envelope.params || {};
  const payload = envelope.payload || {};
  const action = String(params.actionMode || params.action || '').trim().toLowerCase();

  if (mode === 'verify_preflight') {
    const dom = (payload && typeof payload.dom === 'object' && payload.dom) ? payload.dom : payload;
    if (!['accept', 'delete'].includes(action)) {
      return { ok: false, reason: 'action must be accept or delete.' };
    }
    const rawConv = String(params.conversationId || '').trim();
    const cid = (!rawConv.includes(':')) ? normalizeConvId(rawConv) : '';
    if (!cid || dom.invalidConversationId === true) {
      return {
        ok: false,
        reason: 'conversationId must be a hyphenated X DM conversation ID (for example 100000001-200000002).'
      };
    }
    if (dom.xchatPinLocked === true) {
      return {
        ok: false,
        reason: 'X Chat is PIN-locked. Unlock your X Chat PIN in a visible Vapor Browser window before responding to message requests.'
      };
    }
    if (dom.pageMatchesRequest !== true) {
      return { ok: false, reason: 'Page URL did not match pending message request /i/chat/requests/' + cid + '.' };
    }
    if (dom.promptPresent !== true) {
      if (dom.composerPresent === true) {
        return {
          ok: false,
          reason: 'Conversation ' + cid + ' is already an accepted DM thread, not a pending request.'
        };
      }
      return { ok: false, reason: 'No pending X message request prompt was found for conversation ' + cid + '.' };
    }
    if (action === 'accept' && (dom.acceptButtonFound !== true || dom.acceptButtonDisabled === true)) {
      return { ok: false, reason: 'Accept button is missing or disabled for message request ' + cid + '.' };
    }
    if (action === 'delete' && (dom.deleteButtonFound !== true || dom.deleteButtonDisabled === true)) {
      return { ok: false, reason: 'Delete button is missing or disabled for message request ' + cid + '.' };
    }
    const senderHandle = String(dom.senderHandle || '').trim();
    const senderName = String(dom.senderName || '').trim();
    const who = senderHandle
      ? ('@' + senderHandle + (senderName ? (' (' + senderName + ')') : ''))
      : (senderName || cid);
    const verb = action === 'accept' ? 'Accept' : 'Delete';
    return {
      ok: true,
      resolved: {
        normalizedConversationId: cid,
        actionMode: action
      },
      summaryDetail: verb + ' X DM request from ' + who + ' (conversation ' + cid + ')'
    };
  }

  if (mode === 'verify_readback') {
    const dom = (payload && (payload.domReadback || payload.dom)) || payload || {};
    const cid = normalizeConvId(params.normalizedConversationId || params.conversationId || dom.conversationId);
    const errorAlert = String(dom.errorAlert || '').trim();
    const mountedAndUnlocked = dom.xchatPinLocked !== true && dom.xchatMounted === true;
    const appliedAccept = mountedAndUnlocked
      && dom.promptStillPresent === false
      && (dom.composerPresent === true || dom.movedToChatUrl === true);
    const appliedDelete = mountedAndUnlocked
      && dom.promptStillPresent === false
      && dom.requestItemStillListed === false
      && (dom.emptyStatePresent === true || (dom.onXChatUrl === true && dom.onRequestConversationUrl === false));
    const applied = action === 'accept' ? appliedAccept : (action === 'delete' ? appliedDelete : false);

    if (errorAlert) {
      if (applied) {
        return {
          status: 'unknown',
          output: null,
          reason: 'X Chat reported an error while state also transitioned for ' + cid + ': ' + errorAlert
        };
      }
      return {
        status: 'unknown',
        output: null,
        reason: 'X Chat reported an error while attempting to ' + action + ' DM request ' + cid + ': ' + errorAlert
      };
    }
    if (dom.promptStillPresent === true) {
      return {
        status: 'unknown',
        output: null,
        reason: 'Message request prompt remained visible after clicking ' + action + ' on conversation ' + cid + '.'
      };
    }
    if (!mountedAndUnlocked) {
      return {
        status: 'unknown',
        output: null,
        reason: 'X Chat was not mounted or became PIN-locked during readback for conversation ' + cid + '.'
      };
    }
    if (action === 'accept') {
      if (appliedAccept) {
        return {
          status: 'applied',
          output: {
            conversationId: cid,
            action,
            url: 'https://x.com/i/chat/' + encodeURIComponent(cid)
          }
        };
      }
      return {
        status: 'unknown',
        output: null,
        reason: 'Request prompt disappeared after clicking accept on ' + cid + ', but neither the chat composer nor /i/chat/' + cid + ' was observed.'
      };
    }
    if (action === 'delete') {
      if (appliedDelete) {
        return {
          status: 'applied',
          output: {
            conversationId: cid,
            action
          }
        };
      }
      return {
        status: 'unknown',
        output: null,
        reason: 'Request prompt disappeared after clicking delete on ' + cid + ', but removal from the message requests list could not be confirmed.'
      };
    }
    return { status: 'unknown', output: null, reason: 'invalid_action' };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
