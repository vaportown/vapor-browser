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
    if (!/^[A-Za-z0-9._-]{1,120}$/.test(handle)) {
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
    const payload = envelope.payload || {};
    const dom = payload.dom || {};
    const viewerHandle = cleanHandle(payload.viewerHandle || '');
    if (dom.pageMatchesHandle !== true) {
      return { ok: false, reason: 'Active LinkedIn tab does not match /in/' + handle + '/.' };
    }
    if (dom.isSelf === true || (viewerHandle && viewerHandle.toLowerCase() === handle.toLowerCase())) {
      return { ok: false, reason: 'Cannot connect with or follow your own LinkedIn profile.' };
    }
    if (dom.topCardFound !== true) {
      return { ok: false, reason: 'LinkedIn profile top card was not found on /in/' + handle + '/.' };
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
    const page = /^https:\/\/www\.linkedin\.com\/in\/([A-Za-z0-9._-]{1,120})\/?(?:[?#].*)?$/i.exec(String(dom.url || ''));
    if (!page || page[1].toLowerCase() !== handle.toLowerCase() || dom.toastConflict === true) {
      return { status: 'unknown', output: null, reason: 'Could not verify the LinkedIn profile and its notices.' };
    }
    const toast = String(dom.toastText || '').trim().replace(/\s+/g, ' ');
    const delayed = /\b(?:offline|timeout|timed out|delayed|pending confirmation|network (?:issue|problem)|connection (?:lost|interrupted))\b/i.test(toast);
    const isErrorToast = delayed || /\b(?:error|failed|could not|cannot|unable|weekly invitation|invitation limit|limit reached|invalid|try again|unavailable|something went wrong)\b/i.test(toast);
    const positiveDom = (action === 'connect' && dom.isPending === true)
      || (action === 'follow' && dom.isFollowing === true)
      || (action === 'unfollow' && dom.isFollowButton === true);
    // Match the whole notice. A global message can negate the action or name another member.
    const name = String(dom.profileName || handle.replace(/[-_.]+/g, ' ')).trim().toLowerCase();
    const message = toast.toLowerCase().replace(/[.!]$/, '').replace(/’/g, "'");
    const member = name.replace(/’/g, "'");
    const positiveToast = (action === 'connect' && (
      /^(?:invitation(?: to connect)? sent|invitation sent\. expand your network|you sent an invitation)$/.test(message) ||
      message === 'invitation sent to ' + member || message === 'you sent an invitation to ' + member
    )) || (action === 'follow' && ['following ', 'you are following ', "you're following ", 'you are now following ', "you're now following "]
      .some(prefix => message === prefix + member))
      || (action === 'unfollow' && ['unfollowed ', 'you unfollowed ', 'you have unfollowed ', 'you are no longer following ', "you're no longer following "]
        .some(prefix => message === prefix + member));
    const reversed = (action === 'follow' && dom.isFollowButton === true)
      || (action === 'unfollow' && dom.isFollowing === true);
    const applied = !reversed && (positiveToast || (positiveDom && !toast));
    const effectiveError = errorAlert || (isErrorToast ? toast : '');
    if (effectiveError) {
      if (positiveDom || positiveToast) {
        return { status: 'unknown', output: null, reason: 'LinkedIn reported an error while positive signals were also observed: ' + effectiveError };
      }
      const weeklyLimit = (value) => typeof value === 'string' && /^You['’]ve reached the weekly invitation limit\.?$/i.test(value.trim());
      if (action === 'connect' && (!errorAlert || weeklyLimit(dom.errorAlert)) && (!toast || weeklyLimit(dom.toastText))) {
        return { status: 'absent', output: null, reason: 'LinkedIn rejected connect: ' + effectiveError };
      }
      return { status: 'unknown', output: null, reason: 'LinkedIn did not confirm ' + action + '.' };
    }
    if (applied) {
      return {
        status: 'applied',
        output: { handle, action, url: dom.url }
      };
    }
    return { status: 'unknown', output: null, reason: 'Could not verify whether LinkedIn ' + action + ' succeeded for /in/' + handle + '/.' };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
