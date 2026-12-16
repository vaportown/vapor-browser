function cleanHandle(raw) {
  return String(raw || '').trim()
    .replace(/^https?:\/\/(?:www\.)?linkedin\.com\/in\//i, '')
    .replace(/^\/?in\//i, '')
    .replace(/\/+$/, '')
    .split(/[/?#]/)[0] || '';
}
export function transform(envelope) {
  if (!envelope) return { ok: false, reason: 'missing_envelope' };
  const params = envelope.params || {};
  const handle = cleanHandle(params.handle);
  const action = String(params.action || '').trim().toLowerCase();
  const note = String(params.note || '').trim();

  if (envelope.mode === 'verify_preflight') {
    if (!/^[A-Za-z0-9_-]{2,120}$/.test(handle)) {
      return { ok: false, reason: 'Provide a valid LinkedIn public profile handle.' };
    }
    if (!['connect', 'follow', 'unfollow'].includes(action)) {
      return { ok: false, reason: 'action must be connect, follow, or unfollow.' };
    }
    if (note && action !== 'connect') {
      return { ok: false, reason: 'note is only supported when action is connect.' };
    }
    if (note.length > 300) {
      return { ok: false, reason: 'LinkedIn invitation note exceeds the 300-character limit.' };
    }
    const dom = (envelope.payload && envelope.payload.dom) || {};
    if (dom.pageMatchesHandle !== true) {
      return { ok: false, reason: 'Active LinkedIn tab does not match /in/' + handle + '/.' };
    }
    if (dom.isSelf === true) {
      return { ok: false, reason: 'Cannot connect with or follow your own LinkedIn profile.' };
    }
    const name = String(dom.profileName || handle).trim();
    let uiFlow = '';
    let connectModalFlow = 'none';

    if (action === 'connect') {
      if (dom.isConnected === true) return { ok: false, reason: 'Already connected (1st degree) with ' + name + '.' };
      if (dom.isPending === true) return { ok: false, reason: 'A connection invitation to ' + name + ' is already pending.' };
      if (dom.hasDirectConnect === true) uiFlow = 'direct_connect';
      else if (dom.hasMoreButton === true) uiFlow = 'more_connect';
      else return { ok: false, reason: 'Connect control was not found on ' + name + ' profile.' };
      connectModalFlow = note ? 'send_with_note' : 'send_without_note';
    } else if (action === 'follow') {
      if (dom.hasDirectFollowing === true) return { ok: false, reason: 'Already following ' + name + '.' };
      if (dom.hasDirectFollow === true) uiFlow = 'direct_follow';
      else if (dom.hasMoreButton === true) uiFlow = 'more_follow';
      else return { ok: false, reason: 'Follow control was not found on ' + name + ' profile.' };
    } else if (action === 'unfollow') {
      if (dom.hasDirectFollow === true && dom.hasDirectFollowing !== true) {
        return { ok: false, reason: 'Not currently following ' + name + '.' };
      }
      if (dom.hasDirectFollowing === true) uiFlow = 'direct_unfollow';
      else if (dom.hasMoreButton === true) uiFlow = 'more_unfollow';
      else return { ok: false, reason: 'Unfollow control was not found on ' + name + ' profile.' };
    }

    const detail = action === 'connect'
      ? ('Connect with ' + name + ' (/in/' + handle + ')' + (note ? (' with note: "' + note.slice(0, 60) + (note.length > 60 ? '...' : '') + '"') : ''))
      : ((action === 'follow' ? 'Follow ' : 'Unfollow ') + name + ' (/in/' + handle + ')');
    return {
      ok: true,
      resolved: { handle, uiFlow, connectModalFlow },
      summaryDetail: detail
    };
  }

  if (envelope.mode === 'verify_readback') {
    const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
    const errorAlert = String(dom.errorAlert || '').trim();
    const toast = String(dom.toastText || '').trim();
    const applied = (action === 'connect' && (dom.isPending === true || /invitation|sent/i.test(toast)))
      || (action === 'follow' && (dom.isFollowing === true || /following/i.test(toast)))
      || (action === 'unfollow' && (dom.isFollowButton === true || /unfollowed/i.test(toast)));
    if (errorAlert) {
      if (applied) {
        return { status: 'unknown', output: null, reason: 'LinkedIn reported an error while positive signals were also observed: ' + errorAlert };
      }
      return { status: 'absent', output: null, reason: 'LinkedIn rejected ' + action + ': ' + errorAlert };
    }
    if (applied) {
      return {
        status: 'applied',
        output: { handle, action, url: String(dom.url || ('https://www.linkedin.com/in/' + handle + '/')) }
      };
    }
    return { status: 'unknown', output: null, reason: 'Could not verify whether LinkedIn ' + action + ' succeeded for /in/' + handle + '/.' };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
