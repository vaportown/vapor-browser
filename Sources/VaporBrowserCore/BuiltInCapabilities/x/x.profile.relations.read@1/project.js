function cleanHandle(raw) {
  return String(raw || '').trim()
    .replace(/^https?:\/\/(?:www\.)?(?:x|twitter)\.com\//i, '')
    .replace(/^@+/, '')
    .split(/[/?#]/)[0] || '';
}
function toIntOrNull(v) {
  if (v === null || v === undefined || typeof v === 'boolean') return null;
  if (typeof v === 'string' && v.trim() === '') return null;
  const n = Number(v);
  return Number.isFinite(n) ? Math.floor(n) : null;
}
function extractTimeline(body, handle) {
  let userResult = body && body.data && body.data.user && body.data.user.result;
  if (userResult && userResult.__typename === 'UserWithVisibilityResults' && userResult.user) {
    userResult = userResult.user;
  }
  if (!userResult || typeof userResult !== 'object') return null;
  const owner = (userResult.core && userResult.core.screen_name) || (userResult.legacy && userResult.legacy.screen_name);
  if (owner && cleanHandle(owner).toLowerCase() !== handle.toLowerCase()) return null;
  const tl = (userResult.timeline && userResult.timeline.timeline)
    || (userResult.timeline_v2 && userResult.timeline_v2.timeline);
  if (tl && Array.isArray(tl.instructions)) return tl.instructions;
  return null;
}
function mapGraphQLUser(rawResult) {
  const u = rawResult && rawResult.__typename === 'UserWithVisibilityResults' ? rawResult.user : rawResult;
  if (!u || typeof u !== 'object') return null;
  const legacy = (u.legacy && typeof u.legacy === 'object') ? u.legacy : {};
  const core = (u.core && typeof u.core === 'object') ? u.core : {};
  const handle = String(core.screen_name || legacy.screen_name || '').trim();
  if (!handle) return null;
  const name = String(core.name || legacy.name || handle).trim();
  const bio = String((u.profile_bio && u.profile_bio.description) || legacy.description || '').trim();
  const rel = (u.relationship_perspectives && typeof u.relationship_perspectives === 'object') ? u.relationship_perspectives : {};
  const avatar = (u.avatar && u.avatar.image_url) || legacy.profile_image_url_https || '';
  return {
    id: String(u.rest_id || u.id || ''),
    handle,
    name,
    bio,
    profileUrl: 'https://x.com/' + handle,
    avatarUrl: String(avatar || ''),
    verified: Boolean(u.is_blue_verified || legacy.verified),
    following: typeof rel.following === 'boolean' ? rel.following : Boolean(legacy.following),
    followedBy: typeof rel.followed_by === 'boolean' ? rel.followed_by : Boolean(legacy.followed_by),
    followersCount: toIntOrNull(legacy.followers_count),
    followingCount: toIntOrNull(legacy.friends_count)
  };
}
const EXPECTED_OPS = {
  followers: '/Followers',
  following: '/Following',
  verified_followers: '/BlueVerifiedFollowers',
  followers_you_follow: '/FollowersYouKnow'
};
function recognizesInstructions(instructions) {
  const hasContent = (entry) => {
    const c = entry && entry.content;
    return c && (c.itemContent || Array.isArray(c.items) || c.cursorType || c.entryType === 'TimelineTimelineCursor');
  };
  return !instructions.length || instructions.some((i) => i && (
    i.type === 'TimelineTerminateTimeline' || i.type === 'TimelineClearCache' || hasContent(i.entry) ||
    (Array.isArray(i.entries) && (!i.entries.length || i.entries.some(hasContent))) ||
    (Array.isArray(i.moduleItems) && (!i.moduleItems.length || i.moduleItems.some((m) => m && m.item)))
  ));
}

export function transform(envelope) {
  if (!envelope) return { ok: false, reason: 'missing_envelope' };
  const params = envelope.params || {};
  const handle = cleanHandle(params.handle);
  if (!/^[A-Za-z0-9_]{1,30}$/.test(handle)) {
    return { ok: false, reason: 'Provide a valid X handle.' };
  }
  const tab = String(params.tab || 'followers').trim().toLowerCase();
  if (!EXPECTED_OPS[tab]) {
    return { ok: false, reason: 'tab must be followers, following, verified_followers, or followers_you_follow.' };
  }
  const parsedMax = Number(params.maxItems);
  const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 30, 100));

  if (envelope.mode === 'project_network') {
    const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
    const expectedOp = EXPECTED_OPS[tab];
    const opPattern = new RegExp(expectedOp.replace('/', '\\/') + '(?:[/?#]|$)');
    let sawContainer = false;
    let sawUserItem = false;
    let nextCursor = '';
    const byHandle = new Map();

    for (const ex of exchanges) {
      if (!ex || Number(ex.status) !== 200 || !ex.body || typeof ex.body !== 'object') continue;
      const url = String(ex.url || '');
      if (!opPattern.test(url)) continue;
      const instructions = extractTimeline(ex.body, handle);
      if (!instructions || !recognizesInstructions(instructions)) continue;
      sawContainer = true;
      for (const instr of instructions) {
        const entries = Array.isArray(instr && instr.entries) ? instr.entries : [];
        for (const entry of entries) {
          const content = entry && entry.content;
          if (!content) continue;
          if (content.cursorType === 'Bottom' && typeof content.value === 'string' && content.value) {
            nextCursor = content.value;
            continue;
          }
          if (content.itemContent && typeof content.itemContent === 'object') {
            const userRes = content.itemContent.user_results && content.itemContent.user_results.result;
            if (!userRes || userRes.__typename !== 'UserUnavailable') {
              sawUserItem = true;
            }
            const mapped = mapGraphQLUser(userRes);
            if (mapped && !byHandle.has(mapped.handle.toLowerCase())) {
              byHandle.set(mapped.handle.toLowerCase(), mapped);
            }
          }
        }
      }
    }
    if (!sawContainer || (sawUserItem && byHandle.size === 0)) {
      return { ok: false, reason: 'x_profile_relations_schema_drift' };
    }
    const items = Array.from(byHandle.values()).slice(0, maxItems);
    return {
      ok: true,
      inspectedCount: items.length,
      output: {
        handle,
        tab,
        items,
        nextCursor: nextCursor || null
      }
    };
  }

  if (envelope.mode === 'project_dom') {
    const raw = envelope.payload || {};
    if (raw.pageMatches !== true) {
      return { ok: false, reason: 'Active X tab does not match the requested profile relations view.' };
    }
    if (raw.containerFound !== true || !Array.isArray(raw.items)) {
      return { ok: false, reason: 'x_profile_relations_dom_unavailable' };
    }
    const rawItems = raw.items;
    const items = rawItems.map((it) => ({
      id: String((it && it.id) || ''),
      handle: String((it && it.handle) || '').trim(),
      name: String((it && it.name) || '').trim(),
      bio: String((it && it.bio) || '').trim(),
      profileUrl: String((it && it.profileUrl) || ''),
      avatarUrl: String((it && it.avatarUrl) || ''),
      verified: Boolean(it && it.verified),
      following: Boolean(it && it.following),
      followedBy: Boolean(it && it.followedBy),
      followersCount: toIntOrNull(it && it.followersCount),
      followingCount: toIntOrNull(it && it.followingCount)
    })).filter((it) => it.handle).slice(0, maxItems);
    if (rawItems.length && !items.length) {
      return { ok: false, reason: 'x_profile_relations_dom_unavailable' };
    }
    return {
      ok: true,
      inspectedCount: items.length,
      output: {
        handle,
        tab,
        items,
        nextCursor: null
      }
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
