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
}export function transform(envelope) {
  if (!envelope) return { ok: false, reason: 'missing_envelope' };
  const params = envelope.params || {};
  const companyId = validateCompanyId(params.companyId);

  if (envelope.mode === 'verify_preflight') {
    if (!companyId) {
      return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
    }
    const text = String(params.text || '').trim();
    if (!text) {
      return { ok: false, reason: 'Company post text must not be empty.' };
    }
    if (text.length > 3000) {
      return { ok: false, reason: 'Company post text exceeds the 3,000-character limit.' };
    }
    const dom = (envelope.payload && envelope.payload.dom) || {};
    if (dom.pageMatchesCompany !== true) {
      return { ok: false, reason: 'Active LinkedIn tab is not on the requested company page admin dashboard.' };
    }
    if (dom.modalAlreadyOpen === true) {
      return { ok: false, reason: 'Close the open LinkedIn post composer before running linkedin.company.post.create@1 so the company page actor can be verified.' };
    }
    if (dom.shareTriggerFound !== true) {
      return { ok: false, reason: 'Company page post composer trigger was not found on the admin dashboard.' };
    }
    const companyLabel = String(dom.companyName || ('company ' + companyId)).trim();
    return {
      ok: true,
      resolved: { companyId },
      summaryDetail: 'Publish company post as ' + companyLabel + ' (company ' + companyId + ')'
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
          reason: 'LinkedIn reported an error while positive post signals were also observed: ' + errorAlert
        };
      }
      return {
        status: 'absent',
        output: null,
        reason: 'LinkedIn rejected the company post: ' + errorAlert
      };
    }
    if (modalClosed || successToast) {
      return {
        status: 'applied',
        output: {
          posted: true,
          companyId: companyId || String(params.companyId || ''),
          postUrl: String(dom.postUrl || '')
        }
      };
    }
    return {
      status: 'unknown',
      output: null,
      reason: 'Company post composer remained open without confirmation toast.'
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
