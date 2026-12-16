function safeDecode(raw) {
  try { return decodeURIComponent(String(raw || '')); } catch (_) { return String(raw || ''); }
}
function validateCompanyId(raw) {
  const s = String(raw || '').trim();
  return /^[0-9]{1,20}$/.test(s) ? s : '';
}
function validateThreadId(raw) {
  const s = String(raw || '').trim();
  if (!s || /^urn:/i.test(s)) return '';
  return /^[A-Za-z0-9_=-]{4,200}$/.test(s) ? s : '';
}
function extractThreadId(urnOrUrl) {
  const s = safeDecode(urnOrUrl).trim();
  if (!s) return '';
  const prefixMatch = s.match(/urn:li:messagingThread:([A-Za-z0-9_=-]{4,200})/);
  if (prefixMatch && prefixMatch[1]) return prefixMatch[1];
  const pathMatch = s.match(/\/thread\/([A-Za-z0-9_=-]{4,200})(?:\/|$|\?)/);
  if (pathMatch && pathMatch[1]) return pathMatch[1];
  const tupleMatch = s.match(/,\s*(2-[A-Za-z0-9_=-]{4,200})\)/);
  if (tupleMatch && tupleMatch[1]) return tupleMatch[1];
  return '';
}
function parseHandleFromProfileUrl(url) {
  const m = String(url || '').match(/\/in\/([^/?#]+)/i);
  return m && m[1] ? safeDecode(m[1]) : '';
}
function mapDistance(raw) {
  const s = String(raw || '').trim().toUpperCase();
  if (s === 'DISTANCE_1' || s === '1ST') return '1st';
  if (s === 'DISTANCE_2' || s === '2ND') return '2nd';
  if (s === 'DISTANCE_3' || s === '3RD') return '3rd';
  if (s === 'SELF') return 'self';
  return '';
}
function memberName(member) {
  if (!member || typeof member !== 'object') return '';
  const first = typeof member.firstName === 'string'
    ? member.firstName
    : String((member.firstName && member.firstName.text) || '');
  const last = typeof member.lastName === 'string'
    ? member.lastName
    : String((member.lastName && member.lastName.text) || '');
  return (first + ' ' + last).trim();
}
function mapParticipant(p) {
  if (!p || typeof p !== 'object') return null;
  const pt = p.participantType || {};
  if (pt.member && typeof pt.member === 'object') {
    const m = pt.member;
    const profileUrl = String(m.profileUrl || '');
    const headline = typeof m.headline === 'string' ? m.headline : String((m.headline && m.headline.text) || '');
    return {
      name: memberName(m),
      handle: parseHandleFromProfileUrl(profileUrl),
      profileUrl,
      headline: headline.trim(),
      distance: mapDistance(m.distance),
      isCompany: false
    };
  }
  if (pt.organization && typeof pt.organization === 'object') {
    const org = pt.organization;
    const name = typeof org.name === 'string' ? org.name : String((org.name && org.name.text) || '');
    const profileUrl = String(org.pageUrl || org.url || '');
    return {
      name: name.trim(),
      handle: '',
      profileUrl,
      headline: '',
      distance: '',
      isCompany: true
    };
  }
  return null;
}
function findElementsByKeyPrefix(data, prefix) {
  if (!data || typeof data !== 'object') return null;
  for (const k of Object.keys(data)) {
    if (k.startsWith(prefix)) {
      const node = data[k];
      if (node && typeof node === 'object' && Array.isArray(node.elements)) {
        return node.elements;
      }
    }
  }
  return null;
}
function toFiniteIntOrNull(v) {
  if (v === null || v === undefined || typeof v === 'boolean') return null;
  if (typeof v === 'string' && v.trim() === '') return null;
  const n = Number(v);
  return Number.isFinite(n) ? Math.floor(n) : null;
}
function urlMatchesMailbox(decodedUrl, companyId) {
  if (companyId) {
    if (/fsd_pageMailbox:[0-9]+/.test(decodedUrl)) return true;
    const re = new RegExp('(?:fsd_company|company|fsd_organizationalPage|organizationalPage):' + companyId + '(?:[^0-9]|$)');
    return re.test(decodedUrl);
  }
  return !/(?:fsd_pageMailbox|fsd_company|company|fsd_organizationalPage|organizationalPage):[0-9]+/.test(decodedUrl);
}
function extractPageMailboxId(decodedUrl) {
  const m = decodedUrl.match(/fsd_pageMailbox:([0-9]+)/);
  return m && m[1] ? m[1] : '';
}
function pathMatchesLinkedInThread(pathname, threadId, companyId) {
  const p = safeDecode(pathname);
  if (companyId) {
    const m = p.match(/^\/company\/([0-9]+)\/admin\/inbox\/thread\/([^/?#]+)\/?$/);
    return Boolean(m && m[1] === companyId && m[2] === threadId);
  }
  const m = p.match(/^\/messaging\/thread\/([^/?#]+)\/?$/);
  return Boolean(m && m[1] === threadId);
}function parseProfileIds(raw) {
  const tokens = String(raw || '').split(',').map((s) => s.trim());
  if (tokens.length === 0 || tokens.length > 25) return { ok: false, reason: 'profileIds must provide between 1 and 25 comma-separated IDs.' };
  const seen = new Set();
  const out = [];
  for (const tok of tokens) {
    if (!/^[A-Za-z0-9_-]{4,128}$/.test(tok)) {
      return { ok: false, reason: 'Invalid profileId "' + tok + '". Use profileId values from linkedin.company.invitable.read@1.' };
    }
    if (!seen.has(tok)) {
      seen.add(tok);
      out.push(tok);
    }
  }
  if (out.length === 0 || out.length > 25) {
    return { ok: false, reason: 'profileIds must provide between 1 and 25 unique IDs.' };
  }
  return { ok: true, ids: out };
}

export function transform(envelope) {
  if (!envelope) return { ok: false, reason: 'missing_envelope' };
  const params = envelope.params || {};
  const companyId = validateCompanyId(params.companyId);
  const parsedIds = parseProfileIds(params.profileIds);

  if (envelope.mode === 'verify_preflight') {
    if (!companyId) {
      return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
    }
    if (!parsedIds.ok) {
      return { ok: false, reason: parsedIds.reason };
    }
    const ids = parsedIds.ids;
    const dom = (envelope.payload && envelope.payload.dom) || {};
    if (dom.pageMatchesCompany !== true) {
      return { ok: false, reason: 'Active LinkedIn tab is not on the requested company page follower analytics view.' };
    }
    if (dom.modalFound !== true) {
      return { ok: false, reason: 'LinkedIn invite-to-follow dialog did not open for this company page.' };
    }
    const creditsAvail = toFiniteIntOrNull(dom.creditsAvailable);
    const creditsTotal = toFiniteIntOrNull(dom.creditsTotal);
    if (creditsAvail === null || creditsAvail < 0) {
      return { ok: false, reason: 'Could not verify remaining LinkedIn invite credits before sending.' };
    }
    if (creditsAvail < ids.length) {
      return { ok: false, reason: 'Insufficient LinkedIn invite credits (' + creditsAvail + ' available, ' + ids.length + ' requested).' };
    }
    const preselectedCount = toFiniteIntOrNull(dom.preselectedCount);
    if (preselectedCount !== null && preselectedCount > 0) {
      return { ok: false, reason: 'Clear already-selected connections in the invite dialog before preparing linkedin.company.invite_followers@1.' };
    }

    const domTargets = Array.isArray(dom.targets) ? dom.targets : [];
    const byId = {};
    for (const t of domTargets) {
      if (t && typeof t.profileId === 'string') byId[t.profileId] = t;
    }
    const names = [];
    for (const pid of ids) {
      const t = byId[pid];
      if (!t || t.found !== true || t.visible !== true) {
        return { ok: false, reason: 'Connection ' + pid + ' is not visible in the invite dialog. Pass query or verify with linkedin.company.invitable.read@1.' };
      }
      if (t.disabled === true) {
        return { ok: false, reason: 'Connection ' + pid + ' is already following or already invited (checkbox disabled).' };
      }
      if (t.checked === true) {
        return { ok: false, reason: 'Connection ' + pid + ' is already checked in the invite dialog.' };
      }
      names.push(String(t.name || pid).trim());
    }
    const companyLabel = String(dom.companyName || ('company ' + companyId)).trim();
    const remaining = creditsAvail - ids.length;
    const creditSummary = creditsTotal !== null && creditsTotal > 0
      ? (creditsAvail + ' -> ' + remaining + '/' + creditsTotal + ' credits')
      : (creditsAvail + ' -> ' + remaining + ' credits');
    const namesPreview = names.length <= 3 ? names.join(', ') : (names.slice(0, 3).join(', ') + ' +' + (names.length - 3) + ' more');
    const noun = ids.length === 1 ? 'connection' : 'connections';
    return {
      ok: true,
      resolved: {
        companyId,
        normalizedProfileIds: ids.join(',')
      },
      summaryDetail: 'Invite ' + ids.length + ' ' + noun + ' (' + namesPreview + ') to follow ' + companyLabel + ' (' + creditSummary + ')'
    };
  }

  if (envelope.mode === 'verify_readback') {
    const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
    const errorAlert = String(dom.errorAlert || '').trim();
    const modalClosed = dom.modalClosed === true;
    const successToast = dom.successToast === true;
    const positive = modalClosed || successToast;

    if (errorAlert) {
      if (positive) {
        return {
          status: 'unknown',
          output: null,
          reason: 'LinkedIn reported an error while positive invite signals were also observed: ' + errorAlert
        };
      }
      return {
        status: 'absent',
        output: null,
        reason: 'LinkedIn rejected the follow invitation: ' + errorAlert
      };
    }
    if (modalClosed || successToast) {
      return {
        status: 'applied',
        output: {
          invited: true,
          companyId: companyId || String(params.companyId || ''),
          invitedCount: parsedIds.ok ? parsedIds.ids.length : 0
        }
      };
    }
    return {
      status: 'unknown',
      output: null,
      reason: 'Invite dialog remained open without confirmation toast.'
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
