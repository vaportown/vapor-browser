export function transform(envelope) {
  if (!envelope) return { ok: false, reason: 'missing_envelope' };
  const params = envelope.params || {};
  const action = String(params.action || '').trim().toLowerCase();
  const reqId = String(params.invitationId || '').trim().replace(/^urn:li:invitation:/i, '');
  const reqHandle = String(params.senderHandle || '').trim();

  if (envelope.mode === 'verify_preflight') {
    if (action !== 'accept' && action !== 'ignore') {
      return { ok: false, reason: 'action must be accept or ignore.' };
    }
    if (!reqId && !reqHandle) {
      return { ok: false, reason: 'Provide invitationId or senderHandle from linkedin.network.invitations.read@1.' };
    }
    if (reqId && !/^[0-9]{1,32}$/.test(reqId)) {
      return { ok: false, reason: 'invitationId must be numeric.' };
    }
    const dom = (envelope.payload && envelope.payload.dom) || {};
    if (dom.pageMatches !== true) {
      return { ok: false, reason: 'Active LinkedIn tab is not on the received invitations manager.' };
    }
    const count = Number(dom.matchCount || 0);
    if (count > 1) {
      return { ok: false, reason: 'Multiple pending invitations matched; pass an exact invitationId.' };
    }
    if (count === 0 || !dom.match) {
      return { ok: false, reason: 'No matching pending LinkedIn invitation was found.' };
    }
    const m = dom.match;
    const invId = String(m.invitationId || '').trim();
    if (!/^[0-9]{1,32}$/.test(invId)) {
      return { ok: false, reason: 'Matched invitation card has an invalid invitationId.' };
    }
    if (action === 'accept' && m.hasAccept !== true) {
      return { ok: false, reason: 'Accept button is not visible on the matched invitation card.' };
    }
    if (action === 'ignore' && m.hasIgnore !== true) {
      return { ok: false, reason: 'Ignore button is not visible on the matched invitation card.' };
    }
    const senderName = String(m.senderName || m.senderHandle || invId).trim();
    const verb = action === 'accept' ? 'Accept' : 'Ignore';
    return {
      ok: true,
      resolved: { resolvedInvitationId: invId, senderHandle: String(m.senderHandle || '') },
      summaryDetail: verb + ' LinkedIn connection invitation from ' + senderName + (m.senderHandle ? (' (/in/' + m.senderHandle + ')') : '')
    };
  }

  if (envelope.mode === 'verify_readback') {
    const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
    const errorAlert = String(dom.errorAlert || '').trim();
    const cardGone = dom.cardGone === true;
    if (errorAlert) {
      if (cardGone) {
        return { status: 'unknown', output: null, reason: 'LinkedIn reported an error while the invitation card also disappeared: ' + errorAlert };
      }
      return { status: 'absent', output: null, reason: 'LinkedIn rejected invitation ' + action + ': ' + errorAlert };
    }
    if (cardGone) {
      return {
        status: 'applied',
        output: {
          invitationId: String(params.resolvedInvitationId || reqId),
          senderHandle: String(params.senderHandle || ''),
          action
        }
      };
    }
    return { status: 'unknown', output: null, reason: 'Invitation card remained visible after ' + action + '.' };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
