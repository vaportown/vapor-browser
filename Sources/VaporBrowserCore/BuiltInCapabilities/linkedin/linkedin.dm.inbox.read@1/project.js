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
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 50));
  const unreadOnly = params.unreadOnly === true || String(params.unreadOnly || '').toLowerCase() === 'true';
  const rawCompany = String(params.companyId || '').trim();
  const companyId = rawCompany ? validateCompanyId(rawCompany) : '';
  if (rawCompany && !companyId) {
    return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
  }
  const mailbox = companyId ? ('company:' + companyId) : 'personal';

  if (envelope.mode === 'project_network') {
    const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
    const byId = new Map();
    const matchedPageMailboxes = new Set();
    let sawExplicitCompanyUrn = false;
    let sawValidContainer = false;
    let sawRows = false;
    for (const ex of exchanges) {
      if (!ex || Number(ex.status) !== 200 || !ex.body || typeof ex.body !== 'object') continue;
      const decodedUrl = safeDecode(ex.url || '');
      if (!decodedUrl.includes('messengerConversations')) continue;
      if (!urlMatchesMailbox(decodedUrl, companyId)) continue;
      const elements = findElementsByKeyPrefix(ex.body.data, 'messengerConversations');
      if (!Array.isArray(elements)) continue;
      if (companyId) {
        const pmb = extractPageMailboxId(decodedUrl);
        if (pmb) matchedPageMailboxes.add(pmb);
        const explicitRe = new RegExp('(?:fsd_company|company|fsd_organizationalPage|organizationalPage):' + companyId + '(?:[^0-9]|$)');
        if (explicitRe.test(decodedUrl)) sawExplicitCompanyUrn = true;
      }
      sawValidContainer = true;
      if (elements.length) sawRows = true;
      for (const c of elements) {
        if (!c || typeof c !== 'object') continue;
        const threadId = extractThreadId(c.backendUrn || c.conversationUrl || c.entityUrn || '');
        if (!threadId || byId.has(threadId)) continue;
        const rawParts = Array.isArray(c.conversationParticipants) ? c.conversationParticipants : [];
        const participants = rawParts.map(mapParticipant).filter(Boolean);
        const title = String(c.title || '').trim()
          || participants.map((p) => p.name).filter(Boolean).join(', ')
          || threadId;
        const unreadCount = Number.isFinite(Number(c.unreadCount)) ? Math.max(0, Math.floor(Number(c.unreadCount))) : 0;
        const unread = unreadCount > 0 || c.read === false;
        const msgArr = c.messages && Array.isArray(c.messages.elements) ? c.messages.elements : [];
        const latest = msgArr[0] || null;
        let lastMessage = null;
        if (latest && typeof latest === 'object') {
          const senderMember = latest.sender && latest.sender.participantType && latest.sender.participantType.member;
          const senderOrg = latest.sender && latest.sender.participantType && latest.sender.participantType.organization;
          const sName = senderMember
            ? memberName(senderMember)
            : (senderOrg ? String((senderOrg.name && senderOrg.name.text) || senderOrg.name || '').trim() : '');
          const ts = Number(latest.deliveredAt);
          lastMessage = {
            text: String((latest.body && latest.body.text) || latest.subject || '').trim(),
            deliveredAtMs: Number.isFinite(ts) && ts > 0 ? Math.floor(ts) : null,
            senderName: sName
          };
        }
        const lastActivityNum = Number(c.lastActivityAt);
        const url = companyId
          ? ('https://www.linkedin.com/company/' + companyId + '/admin/inbox/thread/' + encodeURIComponent(threadId) + '/')
          : ('https://www.linkedin.com/messaging/thread/' + encodeURIComponent(threadId) + '/');
        byId.set(threadId, {
          threadId,
          threadUrn: String(c.backendUrn || c.entityUrn || ''),
          title,
          participants,
          unread,
          unreadCount,
          groupChat: Boolean(c.groupChat),
          lastActivityMs: Number.isFinite(lastActivityNum) && lastActivityNum > 0 ? Math.floor(lastActivityNum) : null,
          lastMessage,
          url,
          mailbox
        });
      }
    }
    if (!sawValidContainer || (sawRows && !byId.size)) {
      return { ok: false, reason: 'linkedin_dm_inbox_schema_drift' };
    }
    if (companyId && matchedPageMailboxes.size > 1 && !sawExplicitCompanyUrn) {
      return { ok: false, reason: 'ambiguous_company_page_mailbox' };
    }
    let items = Array.from(byId.values());
    items.sort((a, b) => (b.lastActivityMs || 0) - (a.lastActivityMs || 0));
    if (unreadOnly) {
      items = items.filter((it) => it.unread === true);
    }
    items = items.slice(0, maxItems);
    return {
      ok: true,
      inspectedCount: items.length,
      output: { mailbox, items }
    };
  }

  if (envelope.mode === 'project_dom') {
    const raw = envelope.payload || {};
    if (raw.pageMatchesMailbox !== true) {
      return { ok: false, reason: 'Active LinkedIn tab does not match the requested messaging mailbox.' };
    }
    if (raw.containerFound !== true || !Array.isArray(raw.items)) {
      return { ok: false, reason: 'linkedin_dm_inbox_dom_unavailable' };
    }
    const rawItems = raw.items;
    let items = rawItems.map((it) => {
      const tid = String((it && it.threadId) || '').trim();
      const url = tid
        ? (companyId
          ? ('https://www.linkedin.com/company/' + companyId + '/admin/inbox/thread/' + encodeURIComponent(tid) + '/')
          : ('https://www.linkedin.com/messaging/thread/' + encodeURIComponent(tid) + '/'))
        : '';
      return {
        threadId: tid,
        threadUrn: tid ? ('urn:li:messagingThread:' + tid) : '',
        title: String((it && it.title) || '').trim(),
        participants: [],
        unread: Boolean(it && it.unread),
        unreadCount: Number((it && it.unreadCount) || 0),
        groupChat: false,
        lastActivityMs: null,
        lastMessage: {
          text: String((it && it.snippet) || '').trim(),
          deliveredAtMs: null,
          senderName: '',
          timeLabel: String((it && it.timeLabel) || '').trim()
        },
        url,
        mailbox
      };
    }).filter((it) => it.title || it.threadId);
    if (rawItems.length && !items.length) {
      return { ok: false, reason: 'linkedin_dm_inbox_dom_unavailable' };
    }
    if (unreadOnly) {
      items = items.filter((it) => it.unread === true);
    }
    items = items.slice(0, maxItems);
    return {
      ok: true,
      inspectedCount: items.length,
      output: { mailbox, items }
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
