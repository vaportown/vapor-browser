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
  const threadId = validateThreadId(params.threadId);
  if (!threadId) {
    return { ok: false, reason: 'Provide a valid threadId from linkedin.dm.inbox.read@1 (without urn:li: prefix).' };
  }
  const rawCompany = String(params.companyId || '').trim();
  const companyId = rawCompany ? validateCompanyId(rawCompany) : '';
  if (rawCompany && !companyId) {
    return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
  }
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 25, 100));
  const mailbox = companyId ? ('company:' + companyId) : 'personal';

  if (envelope.mode === 'project_network') {
    const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
    const byId = new Map();
    const matchedPageMailboxes = new Set();
    let sawExplicitCompanyUrn = false;
    let sawValidContainer = false;
    let sawRows = false;
    const escapedTid = threadId.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const tidRe = new RegExp('(?:^|[:,/(])' + escapedTid + '(?:$|[,)/&])');

    for (const ex of exchanges) {
      if (!ex || Number(ex.status) !== 200 || !ex.body || typeof ex.body !== 'object') continue;
      const decodedUrl = safeDecode(ex.url || '');
      if (!decodedUrl.includes('messengerMessages')) continue;
      if (!tidRe.test(decodedUrl)) continue;
      if (!urlMatchesMailbox(decodedUrl, companyId)) continue;
      const elements = findElementsByKeyPrefix(ex.body.data, 'messengerMessages');
      if (!Array.isArray(elements)) continue;
      if (companyId) {
        const pmb = extractPageMailboxId(decodedUrl);
        if (pmb) matchedPageMailboxes.add(pmb);
        const explicitRe = new RegExp('(?:fsd_company|company|fsd_organizationalPage|organizationalPage):' + companyId + '(?:[^0-9]|$)');
        if (explicitRe.test(decodedUrl)) sawExplicitCompanyUrn = true;
      }
      sawValidContainer = true;
      if (elements.length) sawRows = true;
      for (const m of elements) {
        if (!m || typeof m !== 'object') continue;
        const messageId = String(m.entityUrn || m.backendUrn || '').trim();
        if (!messageId || byId.has(messageId)) continue;
        const sender = m.sender || {};
        const p = mapParticipant(sender);
        const ts = Number(m.deliveredAt);
        const text = String((m.body && m.body.text) || '').trim();
        const subject = String(m.subject || '').trim();
        byId.set(messageId, {
          messageId,
          text,
          subject,
          deliveredAtMs: Number.isFinite(ts) && ts > 0 ? Math.floor(ts) : null,
          senderName: p ? p.name : '',
          senderHandle: p ? p.handle : '',
          senderProfileUrl: p ? p.profileUrl : '',
          senderUrn: String(sender.hostIdentityUrn || '')
        });
      }
    }
    if (!sawValidContainer || (sawRows && !byId.size)) {
      return { ok: false, reason: 'linkedin_dm_thread_schema_drift' };
    }
    if (companyId && matchedPageMailboxes.size > 1 && !sawExplicitCompanyUrn) {
      return { ok: false, reason: 'ambiguous_company_page_mailbox' };
    }
    const messages = Array.from(byId.values());
    messages.sort((a, b) => (a.deliveredAtMs || 0) - (b.deliveredAtMs || 0));
    const clipped = messages.slice(-maxItems);
    return {
      ok: true,
      inspectedCount: clipped.length,
      output: {
        threadId,
        mailbox,
        source: 'graphql',
        messages: clipped
      }
    };
  }

  if (envelope.mode === 'project_dom') {
    const raw = envelope.payload || {};
    if (raw.pageMatchesThread !== true) {
      return { ok: false, reason: 'Active LinkedIn tab does not match the requested threadId.' };
    }
    if (raw.containerFound !== true || !Array.isArray(raw.messages)) {
      return { ok: false, reason: 'linkedin_dm_thread_dom_unavailable' };
    }
    const rawMsgs = raw.messages;
    const clipped = rawMsgs.slice(-maxItems).map((m) => ({
      messageId: String((m && m.messageId) || ''),
      text: String((m && m.text) || ''),
      subject: '',
      deliveredAtMs: null,
      senderName: String((m && m.senderName) || ''),
      senderHandle: String((m && m.senderHandle) || ''),
      senderProfileUrl: String((m && m.senderProfileUrl) || ''),
      timeLabel: String((m && m.timeLabel) || '')
    })).filter((m) => m.messageId || m.text.trim());
    if (rawMsgs.length && !clipped.length) {
      return { ok: false, reason: 'linkedin_dm_thread_dom_unavailable' };
    }
    return {
      ok: true,
      inspectedCount: clipped.length,
      output: {
        threadId,
        mailbox,
        source: 'dom',
        messages: clipped
      }
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
