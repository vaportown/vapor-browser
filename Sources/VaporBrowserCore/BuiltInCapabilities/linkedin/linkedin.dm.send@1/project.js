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
}function validateRecipientProfileId(raw) {
  const s = String(raw || '').trim();
  if (!s || /^urn:/i.test(s)) return '';
  return /^[A-Za-z0-9_-]{8,120}$/.test(s) ? s : '';
}
function validateResolvedThreadId(raw) {
  const tid = validateThreadId(raw);
  if (!tid || tid.toLowerCase() === 'new') return '';
  return tid;
}
export function transform(envelope) {
  if (!envelope) return { ok: false, reason: 'missing_envelope' };
  const params = envelope.params || {};
  const rawThread = String(params.threadId || '').trim();
  const threadId = validateResolvedThreadId(rawThread);
  const rawRecipient = String(params.recipientProfileId || '').trim();
  const recipientProfileId = rawRecipient ? validateRecipientProfileId(rawRecipient) : '';
  const rawCompany = String(params.companyId || '').trim();
  const companyId = rawCompany ? validateCompanyId(rawCompany) : '';
  const mailbox = companyId ? ('company:' + companyId) : 'personal';

  if (envelope.mode === 'verify_preflight') {
    const text = String(params.text || '').trim();
    if (!text) {
      return { ok: false, reason: 'Direct message text must not be empty.' };
    }
    if (text.length > 8000) {
      return { ok: false, reason: 'Direct message text exceeds the 8,000-character limit.' };
    }
    if (rawCompany && !companyId) {
      return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
    }
    if (rawThread && rawRecipient) {
      return { ok: false, reason: 'Specify either threadId or recipientProfileId, not both.' };
    }
    if (companyId && rawRecipient) {
      return { ok: false, reason: 'companyId inbox replies require an existing threadId; recipientProfileId is only supported for personal messages.' };
    }
    if (!rawThread && !rawRecipient) {
      return { ok: false, reason: 'Provide threadId (existing thread) or recipientProfileId (new personal message).' };
    }
    if (rawThread && !threadId) {
      return { ok: false, reason: 'Provide a valid threadId from linkedin.dm.inbox.read@1 (without urn:li: prefix).' };
    }
    if (rawRecipient && !recipientProfileId) {
      return { ok: false, reason: 'recipientProfileId must be a valid LinkedIn profileId without urn:li: prefix (for example ACoAA0000000002).' };
    }

    const dom = (envelope.payload && envelope.payload.dom) || {};
    let matches = dom.pageMatchesThread === true;
    if (threadId && typeof dom.urlPathname === 'string') {
      matches = matches && pathMatchesLinkedInThread(dom.urlPathname, threadId, companyId);
    } else if (recipientProfileId) {
      const p = safeDecode(typeof dom.urlPathname === 'string' ? dom.urlPathname : '');
      const onCompose = /^\/messaging\/compose\/?$/.test(p) && String(dom.urlRecipientParam || '').trim() === recipientProfileId;
      matches = matches && onCompose;
    }
    if (!matches) {
      return {
        ok: false,
        reason: recipientProfileId
          ? 'Active LinkedIn tab is not on /messaging/compose/?recipient=' + recipientProfileId + '; pass an existing threadId from linkedin.dm.inbox.read@1 if a thread already exists.'
          : 'Active LinkedIn tab does not match the requested threadId and mailbox.'
      };
    }
    if (recipientProfileId && dom.hasMountedRecipient !== true) {
      return { ok: false, reason: 'Recipient pill did not mount for recipientProfileId ' + recipientProfileId + '; verify you can message this member.' };
    }
    if (dom.composerFound !== true || dom.composerDisabled === true) {
      return { ok: false, reason: 'LinkedIn message composer is not ready or is disabled in this thread.' };
    }
    const attachmentCount = Number((envelope.payload && envelope.payload.attachmentCount) || 0);
    if (attachmentCount > 0 && dom.fileInputFound !== true) {
      return { ok: false, reason: 'LinkedIn message attachment input is not available in this thread.' };
    }
    const recipient = String(dom.recipientName || threadId || recipientProfileId).trim();
    const companyLabel = String(dom.companyName || '').trim();
    const detail = companyId
      ? ('LinkedIn company inbox (' + (companyLabel || companyId) + ') DM to ' + recipient)
      : (recipientProfileId ? ('LinkedIn new DM to ' + recipient) : ('LinkedIn DM to ' + recipient));
    const mailboxScope = companyId ? 'company' : 'personal';
    const sendMode = dom.hasSendButton === true
      ? (companyId ? 'company_button' : 'personal_button')
      : (companyId ? 'company_enter' : 'personal_enter');
    const resolved = { mailbox, mailboxScope, sendMode };
    if (threadId) resolved.threadId = threadId;
    if (recipientProfileId) resolved.recipientProfileId = recipientProfileId;
    return {
      ok: true,
      resolved,
      summaryDetail: detail
    };
  }

  if (envelope.mode === 'verify_readback') {
    const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
    const errorAlert = String(dom.errorAlert || '').trim();
    const messageFound = dom.messageFound === true;
    const composerPresent = dom.composerPresent === true;
    const composerCleared = composerPresent && dom.composerCleared === true;
    if (threadId && typeof dom.urlPathname === 'string' && dom.urlPathname && !pathMatchesLinkedInThread(dom.urlPathname, threadId, companyId)) {
      return {
        status: 'unknown',
        output: null,
        reason: 'Active LinkedIn tab navigated away from the requested thread before readback completed.'
      };
    }
    const confirmedMessage = messageFound && (!composerPresent || composerCleared);
    const positive = confirmedMessage || dom.composerCleared === true;

    if (errorAlert) {
      if (positive) {
        return {
          status: 'unknown',
          output: null,
          reason: 'LinkedIn reported an error while positive send signals were also observed: ' + errorAlert
        };
      }
      // A delivery error can arrive before the thread catches up with the send.
      if (typeof dom.errorAlert === 'string' && /^Message could not be sent\.?$/i.test(errorAlert)) {
        return { status: 'absent', output: null, reason: 'LinkedIn rejected the direct message: ' + errorAlert };
      }
      return { status: 'unknown', output: null, reason: 'LinkedIn did not confirm the direct message.' };
    }
    if (confirmedMessage) {
      const fromDom = validateResolvedThreadId(dom.resolvedThreadId || extractThreadId(dom.url || ''));
      const finalThread = threadId || fromDom;
      const out = {
        sent: true,
        threadId: finalThread,
        mailbox,
        url: String(dom.url || '')
      };
      if (recipientProfileId) out.recipientProfileId = recipientProfileId;
      return { status: 'applied', output: out };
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
        : 'Could not verify whether the LinkedIn direct message was delivered.'
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
