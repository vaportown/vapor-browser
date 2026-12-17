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
    const page = /^https:\/\/x\.com\/([A-Za-z0-9_]{1,30})\/?(?:[?#].*)?$/i.exec(String(dom.url || ''));
    const toast = String(dom.toastText || '').trim().replace(/\s+/g, ' ');
    // A global notice can refer to another profile or to the opposite action.
    const notice = /^(?:you(?: have|['’]ve)? )?(muted|unmuted|blocked|unblocked) @([A-Za-z0-9_]{1,30})[.!]?$/i.exec(toast);
    const verb = { mute: 'muted', unmute: 'unmuted', block: 'blocked', unblock: 'unblocked' }[action];
    const confirmed = notice && notice[1].toLowerCase() === verb && notice[2].toLowerCase() === handle.toLowerCase();
    const isMuted = dom.isMutedBanner === true;
    const isBlocked = dom.isBlockedControl === true;
    const hasFollowButton = dom.hasFollowButton === true;
    // Header text can include a profile bio. Require a notice naming the muted account.
    const applied = (action === 'mute' && confirmed)
      || (action === 'unmute' && !isMuted && confirmed)
      || (action === 'block' && !hasFollowButton && (isBlocked || confirmed))
      || (action === 'unblock' && !isBlocked && (confirmed || hasFollowButton));
    if (errorAlert) {
      if (applied) {
        return { status: 'unknown', output: null, reason: 'X reported an error while moderation signals were also seen: ' + errorAlert };
      }
      return { status: 'unknown', output: null, reason: 'X could not confirm ' + action + '. ' + errorAlert };
    }
    if (page && page[1].toLowerCase() === handle.toLowerCase() && applied &&
        dom.toastConflict !== true && (!toast || confirmed)) {
      return {
        status: 'applied',
        output: { handle, action, url: dom.url }
      };
    }
    return { status: 'unknown', output: null, reason: 'Could not verify whether ' + action + ' succeeded for @' + handle + '.' };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
