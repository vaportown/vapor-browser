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
    if (action !== 'follow' && action !== 'unfollow') {
      return { ok: false, reason: 'action must be follow or unfollow.' };
    }
    const payload = envelope.payload || {};
    const dom = payload.dom || {};
    const viewerHandle = cleanHandle(payload.viewerHandle || '');
    if (dom.pageMatchesHandle !== true) {
      return { ok: false, reason: 'Active X tab does not match the requested profile handle.' };
    }
    if (dom.isSelf === true || (viewerHandle && viewerHandle.toLowerCase() === handle.toLowerCase())) {
      return { ok: false, reason: 'Cannot follow or unfollow your own X profile.' };
    }
    if (dom.emptyState === true) {
      return { ok: false, reason: 'Target X profile is unavailable or suspended.' };
    }
    const userId = String(dom.userId || '').trim();
    if (!/^[0-9]{1,32}$/.test(userId)) {
      return { ok: false, reason: 'Could not locate the profile header follow control for @' + handle + '.' };
    }
    if (dom.buttonAriaMatchesHandle !== true) {
      return { ok: false, reason: 'Profile header follow button does not match @' + handle + '.' };
    }
    const state = String(dom.currentState || 'unknown');
    if (state === 'blocked') {
      return { ok: false, reason: 'Target user @' + handle + ' is currently blocked; unblock first.' };
    }
    if (action === 'follow' && (state === 'following' || state === 'pending')) {
      return { ok: false, reason: 'Already ' + state + ' @' + handle + '.' };
    }
    if (action === 'unfollow' && state !== 'following') {
      return { ok: false, reason: 'Not currently following @' + handle + ' (state: ' + state + ').' };
    }
    const display = String(dom.displayName || '').trim();
    const verb = action === 'follow' ? 'Follow' : 'Unfollow';
    return {
      ok: true,
      resolved: { handle, userId, actionMode: action },
      summaryDetail: verb + ' @' + handle + (display && display.toLowerCase() !== ('@' + handle).toLowerCase() ? (' (' + display + ')') : '')
    };
  }

  if (envelope.mode === 'verify_readback') {
    const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
    const errorAlert = String(dom.errorAlert || '').trim();
    const state = String(dom.currentState || 'unknown');
    const page = /^https:\/\/x\.com\/([A-Za-z0-9_]{1,30})\/?(?:[?#].*)?$/i.exec(String(dom.url || ''));
    const toast = String(dom.toastText || '').trim().replace(/\s+/g, ' ');
    const notice = action === 'follow'
      ? /^(?:(?:you(?: have|['’]ve)? )?followed|(?:you(?: are|['’]re) )?(?:now )?following) @([A-Za-z0-9_]{1,30})[.!]?$/i.exec(toast)
      : /^(?:(?:you(?: have|['’]ve)? )?unfollowed|(?:you(?: are|['’]re) )?no longer following) @([A-Za-z0-9_]{1,30})[.!]?$/i.exec(toast);
    const confirmed = notice && notice[1].toLowerCase() === handle.toLowerCase();
    const applied = action === 'follow'
      ? (state === 'following' || state === 'pending')
      : action === 'unfollow' && state === 'not_following';
    if (errorAlert) {
      if (applied) {
        return { status: 'unknown', output: null, reason: 'X reported an error while state also flipped: ' + errorAlert };
      }
      return { status: 'unknown', output: null, reason: 'X could not confirm ' + action + '. ' + errorAlert };
    }
    if (page && page[1].toLowerCase() === handle.toLowerCase() && applied &&
        dom.toastConflict !== true && (!toast || confirmed)) {
      return {
        status: 'applied',
        output: {
          handle,
          action,
          relationshipState: state,
          url: dom.url
        }
      };
    }
    return {
      status: 'unknown',
      output: null,
      reason: 'Could not verify whether ' + action + ' succeeded for @' + handle + ' (observed state: ' + state + ').'
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
