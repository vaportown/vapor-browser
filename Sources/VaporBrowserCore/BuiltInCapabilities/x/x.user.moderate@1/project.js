function cleanHandle(raw) {
  return String(raw || '').trim()
    .replace(/^https?:\/\/(?:www\.)?(?:x|twitter)\.com\//i, '')
    .replace(/^@+/, '')
    .split(/[/?#]/)[0] || '';
}
export function transform(envelope) {
  if (!envelope) return { ok: false, reason: 'missing_envelope' };
  const params = envelope.params || {};
  const handle = cleanHandle(params.handle);
  const action = String(params.action || '').trim().toLowerCase();

  if (envelope.mode === 'verify_preflight') {
    if (!/^[A-Za-z0-9_]{1,30}$/.test(handle)) {
      return { ok: false, reason: 'Provide a valid X handle.' };
    }
    if (!['mute', 'unmute', 'block', 'unblock'].includes(action)) {
      return { ok: false, reason: 'action must be mute, unmute, block, or unblock.' };
    }
    const payload = envelope.payload || {};
    const dom = payload.dom || {};
    const viewerHandle = cleanHandle(payload.viewerHandle || '');
    if (dom.pageMatchesHandle !== true) {
      return { ok: false, reason: 'Active X tab does not match the requested profile handle.' };
    }
    if (dom.isSelf === true || (viewerHandle && viewerHandle.toLowerCase() === handle.toLowerCase())) {
      return { ok: false, reason: 'Cannot mute or block your own X profile.' };
    }
    if (dom.emptyState === true) {
      return { ok: false, reason: 'Target X profile is unavailable or suspended.' };
    }
    const isMuted = dom.isMuted === true;
    const isBlocked = dom.isBlocked === true;
    if (action === 'mute' && isMuted) return { ok: false, reason: '@' + handle + ' is already muted.' };
    if (action === 'unmute' && !isMuted) return { ok: false, reason: '@' + handle + ' is not currently muted.' };
    if (action === 'block' && isBlocked) return { ok: false, reason: '@' + handle + ' is already blocked.' };
    if (action === 'unblock' && !isBlocked) return { ok: false, reason: '@' + handle + ' is not currently blocked.' };

    const rawUserId = String(dom.userId || '').trim();
    const userId = /^[0-9]{1,32}$/.test(rawUserId) ? rawUserId : '';
    const useHeaderUnblock = action === 'unblock' && dom.hasHeaderUnblock === true && Boolean(userId);
    if (!useHeaderUnblock && dom.userActionsFound !== true) {
      return { ok: false, reason: 'Profile actions menu was not found for @' + handle + '.' };
    }
    const dispatchMode = useHeaderUnblock
      ? 'header_unblock'
      : ((action === 'mute' || action === 'unmute') ? 'menu_mute' : 'menu_block');
    const needsConfirm = (action === 'block' || action === 'unblock') ? 'true' : 'false';
    const display = String(dom.displayName || '').trim();
    const verb = action.charAt(0).toUpperCase() + action.slice(1);
    return {
      ok: true,
      resolved: { handle, userId, dispatchMode, needsConfirm },
      summaryDetail: verb + ' @' + handle + (display && display.toLowerCase() !== ('@' + handle).toLowerCase() ? (' (' + display + ')') : '')
    };
  }

  if (envelope.mode === 'verify_readback') {
    const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
    const errorAlert = String(dom.errorAlert || '').trim();
    const toast = String(dom.toastText || '').trim();
    const strippedToast = toast.replace(/@[A-Za-z0-9_]{1,30}/g, '');
    const isMuted = dom.isMutedBanner === true;
    const isBlocked = dom.isBlockedControl === true;
    const hasFollowButton = dom.hasFollowButton === true;
    const muted = /\bmuted\b/i.test(strippedToast);
    const unmuted = /\bunmuted\b/i.test(strippedToast);
    const blocked = /\bblocked\b/i.test(strippedToast);
    const unblocked = /\bunblocked\b/i.test(strippedToast);
    const applied = (action === 'mute' && !unmuted && (isMuted || muted))
      || (action === 'unmute' && !isMuted && !muted && unmuted)
      || (action === 'block' && !unblocked && (isBlocked || blocked))
      || (action === 'unblock' && !isBlocked && !blocked && (unblocked || hasFollowButton));
    if (errorAlert) {
      if (applied) {
        return { status: 'unknown', output: null, reason: 'X reported an error while moderation signals were also seen: ' + errorAlert };
      }
      return { status: 'unknown', output: null, reason: 'X could not confirm ' + action + '. ' + errorAlert };
    }
    const negated = /\b(?:not|no longer) (?:un)?(?:muted|blocked)\b/i.test(strippedToast);
    if (applied && !negated) {
      return {
        status: 'applied',
        output: { handle, action, url: String(dom.url || ('https://x.com/' + handle)) }
      };
    }
    return { status: 'unknown', output: null, reason: 'Could not verify whether ' + action + ' succeeded for @' + handle + '.' };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
