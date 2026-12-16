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
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 50, 50));
  const rawSlug = String(params.slug || '').trim();
  if (rawSlug && !/^[A-Za-z0-9_-]{1,100}$/.test(rawSlug)) {
    return { ok: false, reason: 'slug must contain only letters, numbers, hyphens, or underscores.' };
  }

  if (envelope.mode === 'build_fetch') {
    const path = rawSlug
      ? ('/voyager/api/organization/companies?q=universalName&universalName=' + encodeURIComponent(rawSlug))
      : ('/voyager/api/organization/companies?q=admin&count=' + maxItems);
    return {
      ok: true,
      path,
      method: 'GET',
      headers: {
        'accept': 'application/vnd.linkedin.normalized+json+2.1',
        'x-restli-protocol-version': '2.0.0'
      }
    };
  }

  if (envelope.mode === 'project_network') {
    const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
    let sawValid = false;
    let sawExpectedElements = false;
    const byId = new Map();

    for (const ex of exchanges) {
      if (!ex || Number(ex.status) !== 200 || !ex.body || typeof ex.body !== 'object') continue;
      const body = ex.body;
      const included = Array.isArray(body.included) ? body.included : null;
      const starElements = body.data && Array.isArray(body.data['*elements']) ? body.data['*elements'] : null;
      const rawElements = Array.isArray(body.elements) ? body.elements : null;
      if (!included && !starElements && !rawElements) continue;
      sawValid = true;
      if ((starElements && starElements.length > 0) || (rawElements && rawElements.length > 0)) {
        sawExpectedElements = true;
      }
      const allowedUrns = starElements ? new Set(starElements.map((u) => String(u || ''))) : null;

      const followingByUrn = {};
      const followingById = {};
      for (const item of (included || [])) {
        if (!item || typeof item !== 'object') continue;
        const t = String(item.$type || '');
        if (t.includes('FollowingInfo')) {
          const urn = String(item.entityUrn || '');
          const count = toFiniteIntOrNull(item.followerCount);
          if (count !== null) {
            if (urn) followingByUrn[urn] = count;
            const idm = urn.match(/:([0-9]{1,20})$/);
            if (idm && idm[1]) followingById[idm[1]] = count;
          }
        }
      }

      const candidates = (included || []).concat(rawElements || []);
      for (const item of candidates) {
        if (!item || typeof item !== 'object') continue;
        const t = String(item.$type || '');
        const urn = String(item.entityUrn || '');
        if (!t.includes('organization.Company') && !/^urn:li:(?:fs_normalized_company|fsd_company|company):[0-9]+$/.test(urn)) {
          continue;
        }
        if (allowedUrns && !allowedUrns.has(urn)) {
          continue;
        }
        const idm = urn.match(/:([0-9]{1,20})$/);
        const companyId = idm && idm[1] ? idm[1] : '';
        if (!companyId || byId.has(companyId)) continue;
        const slug = String(item.universalName || '').trim();
        const name = String(item.name || slug || companyId).trim();
        const followRef = String(item['*followingInfo'] || '');
        const inlineFollowerCount = item.followingInfo ? toFiniteIntOrNull(item.followingInfo.followerCount) : null;
        const followerCount = (followRef && followingByUrn[followRef] !== undefined)
          ? followingByUrn[followRef]
          : (followingById[companyId] !== undefined ? followingById[companyId] : inlineFollowerCount);
        const staffCount = toFiniteIntOrNull(item.staffCount);
        byId.set(companyId, {
          companyId,
          slug,
          name,
          followerCount,
          staffCount,
          eligibleForInviteToFollow: typeof item.eligibleForInviteToFollow === 'boolean' ? item.eligibleForInviteToFollow : null,
          url: 'https://www.linkedin.com/company/' + encodeURIComponent(slug || companyId) + '/',
          adminUrl: 'https://www.linkedin.com/company/' + companyId + '/admin/dashboard/'
        });
      }
    }
    if (!sawValid || (sawExpectedElements && byId.size === 0)) {
      return { ok: false, reason: 'linkedin_company_list_schema_drift' };
    }
    const items = Array.from(byId.values()).slice(0, maxItems);
    return {
      ok: true,
      inspectedCount: items.length,
      output: { items }
    };
  }

  if (envelope.mode === 'project_dom') {
    if (rawSlug) {
      return { ok: false, reason: 'linkedin_company_slug_lookup_requires_voyager' };
    }
    const raw = envelope.payload || {};
    const rawItems = Array.isArray(raw.items) ? raw.items : [];
    const items = rawItems.slice(0, maxItems).map((it) => {
      const cid = validateCompanyId(it && it.companyId);
      return cid ? {
        companyId: cid,
        slug: '',
        name: String((it && it.name) || cid).trim(),
        followerCount: null,
        staffCount: null,
        eligibleForInviteToFollow: null,
        url: 'https://www.linkedin.com/company/' + cid + '/',
        adminUrl: 'https://www.linkedin.com/company/' + cid + '/admin/dashboard/'
      } : null;
    }).filter(Boolean);
    if (items.length === 0) {
      return { ok: false, reason: 'linkedin_company_list_dom_unavailable' };
    }
    return {
      ok: true,
      inspectedCount: items.length,
      output: { items }
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
