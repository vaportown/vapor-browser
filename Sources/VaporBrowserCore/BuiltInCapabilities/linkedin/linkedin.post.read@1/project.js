function liClean(text) {
  return String(text == null ? '' : text).replace(/\s+/g, ' ').trim();
}

function liRawTrimmedLength(text) {
  return String(text == null ? '' : text).trim().length;
}

function liValidPostUrn(raw) {
  const s = String(raw == null ? '' : raw).trim();
  if (/^urn:li:(activity|ugcPost|share):[0-9]{5,24}$/.test(s)) return s;
  return null;
}

function liNormalizeHandle(raw) {
  let s = String(raw == null ? '' : raw).trim();
  s = s.replace(/^https?:\/\/(?:www\.)?linkedin\.com\/(?:in|company|showcase)\//i, '');
  s = s.replace(/^\/?(?:in|company|showcase)\//i, '');
  s = s.replace(/^@+/, '');
  s = s.split(/[/?#]/)[0].trim();
  if (!/^[A-Za-z0-9._-]{1,120}$/.test(s)) return '';
  return s;
}

function liHandleFromUrl(url) {
  const s = String(url == null ? '' : url);
  const m = s.match(/\/(?:in|company|showcase)\/([^/?#]+)/i);
  if (!m) return '';
  try {
    return decodeURIComponent(m[1]);
  } catch (_) {
    return m[1];
  }
}

function liCleanAuthorUrl(url) {
  const s = String(url == null ? '' : url).trim();
  if (!s) return '';
  const q = s.indexOf('?');
  const base = q >= 0 ? s.slice(0, q) : s;
  return base.replace(/\/+$/, '');
}

function liExtractActivityUrn(raw) {
  const s = String(raw == null ? '' : raw);
  const m = s.match(/urn:li:(?:activity|ugcPost|share):[0-9]+/);
  return m ? m[0] : '';
}

function liIndexIncluded(included) {
  const map = Object.create(null);
  if (!Array.isArray(included)) return map;
  for (const item of included) {
    if (!item || typeof item !== 'object') continue;
    if (typeof item.entityUrn === 'string' && item.entityUrn) {
      map[item.entityUrn] = item;
    }
    if (typeof item.dashEntityUrn === 'string' && item.dashEntityUrn) {
      map[item.dashEntityUrn] = item;
    }
    if (typeof item.urn === 'string' && item.urn && !map[item.urn]) {
      map[item.urn] = item;
    }
  }
  return map;
}

function liTextModel(node) {
  if (!node) return '';
  if (typeof node === 'string') return liClean(node);
  if (typeof node.text === 'string') return liClean(node.text);
  if (node.text && typeof node.text.text === 'string') return liClean(node.text.text);
  return '';
}

function liCleanDegree(raw) {
  return liClean(raw).replace(/^[•·\-\s]+/, '').replace(/[•·\-\s]+$/, '').trim();
}

function liCleanRelativeTime(raw) {
  return liClean(raw).replace(/[•·]+/g, ' ').replace(/\s+/g, ' ').trim();
}

function liExtractVectorImage(imgModel) {
  if (!imgModel || typeof imgModel !== 'object') return null;
  const attrs = Array.isArray(imgModel.attributes) ? imgModel.attributes : [];
  let bestUrl = '';
  let bestW = 0;
  let bestH = 0;
  for (const attr of attrs) {
    const vi = attr && (attr.vectorImage || (attr.detailData && attr.detailData.vectorImage));
    if (!vi || typeof vi.rootUrl !== 'string' || !Array.isArray(vi.artifacts)) continue;
    for (const art of vi.artifacts) {
      if (!art || typeof art.fileIdentifyingUrlPathSegment !== 'string') continue;
      const w = Number(art.width || 0);
      const h = Number(art.height || 0);
      if (w * h >= bestW * bestH) {
        bestW = w;
        bestH = h;
        bestUrl = vi.rootUrl + art.fileIdentifyingUrlPathSegment;
      }
    }
  }
  if (!bestUrl) return null;
  const alt = typeof imgModel.accessibilityText === 'string' ? liClean(imgModel.accessibilityText) : '';
  return {
    type: 'image',
    url: bestUrl,
    altText: alt === 'No alternative text description for this image' ? '' : alt,
    width: bestW,
    height: bestH
  };
}

function liExtractUpdateV2(updateV2, byUrn, wrapper, depth) {
  if (!updateV2 || typeof updateV2 !== 'object') return null;
  const d = depth || 0;
  const meta = updateV2.updateMetadata || {};
  const actor = updateV2.actor || {};
  const rawUrn = meta.urn || (wrapper && wrapper.urn) || updateV2.entityUrn || updateV2.dashEntityUrn || '';
  const activityUrn = liExtractActivityUrn(rawUrn);
  const isSponsored = Boolean(
    (wrapper && wrapper.isSponsored === true)
    || String(updateV2.entityUrn || '').includes('sponsoredContent')
    || String(rawUrn).includes('sponsoredContent')
  );

  const shareUrl = updateV2.socialContent && typeof updateV2.socialContent.shareUrl === 'string'
    ? updateV2.socialContent.shareUrl
    : (wrapper && typeof wrapper.permalink === 'string'
      ? wrapper.permalink
      : (activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : ''));

  const actorUrl = actor.navigationContext && typeof actor.navigationContext.actionTarget === 'string'
    ? liCleanAuthorUrl(actor.navigationContext.actionTarget)
    : '';
  const authorHandle = liHandleFromUrl(actorUrl);
  const authorName = liTextModel(actor.name);
  const authorHeadline = liTextModel(actor.description);
  const connectionDegree = liCleanDegree(liTextModel(actor.supplementaryActorInfo));
  const relativeTime = liCleanRelativeTime(liTextModel(actor.subDescription));
  const text = liTextModel(updateV2.commentary);

  const media = [];
  let mediaKind = 'text';
  let article = null;
  const content = updateV2.content;
  if (content && typeof content === 'object') {
    const ctype = String(content.$type || '');
    if (Array.isArray(content.images)) {
      for (const im of content.images) {
        const parsed = liExtractVectorImage(im);
        if (parsed) media.push(parsed);
      }
      if (media.length > 0) mediaKind = 'image';
    }
    if (ctype.includes('Video')) {
      mediaKind = 'video';
      const thumb = liExtractVectorImage(content.thumbnail || content.firstFrame);
      if (thumb) media.push(Object.assign({}, thumb, { type: 'video' }));
    } else if (ctype.includes('Article') || content.title) {
      const artTitle = liTextModel(content.title);
      const artSub = liTextModel(content.subtitle);
      const artUrl = content.navigationContext && typeof content.navigationContext.actionTarget === 'string'
        ? content.navigationContext.actionTarget
        : '';
      if (artTitle || artUrl) {
        article = { title: artTitle, subtitle: artSub, url: artUrl };
        if (mediaKind === 'text') mediaKind = 'article';
      }
      const artImg = liExtractVectorImage(content.largeImage || content.image);
      if (artImg && media.length === 0) media.push(artImg);
    } else if (content.image && media.length === 0) {
      const singleImg = liExtractVectorImage(content.image);
      if (singleImg) {
        media.push(singleImg);
        if (mediaKind === 'text') mediaKind = 'image';
      }
    }
  }

  let socialDetail = null;
  if (typeof updateV2['*socialDetail'] === 'string') {
    socialDetail = byUrn[updateV2['*socialDetail']] || null;
  } else if (updateV2.socialDetail && typeof updateV2.socialDetail === 'object') {
    socialDetail = updateV2.socialDetail;
  }
  let counts = null;
  if (socialDetail && typeof socialDetail['*totalSocialActivityCounts'] === 'string') {
    counts = byUrn[socialDetail['*totalSocialActivityCounts']] || null;
  }
  if (!counts && activityUrn) {
    counts = byUrn['urn:li:fs_socialActivityCounts:' + activityUrn]
      || byUrn['urn:li:fsd_socialActivityCounts:' + activityUrn]
      || null;
  }
  const likes = Number((counts && counts.numLikes != null) ? counts.numLikes : (socialDetail && socialDetail.likes && socialDetail.likes.paging ? socialDetail.likes.paging.total : 0)) || 0;
  const comments = Number((counts && counts.numComments != null) ? counts.numComments : (socialDetail && socialDetail.comments && socialDetail.comments.paging ? socialDetail.comments.paging.total : 0)) || 0;
  const reposts = Number((counts && counts.numShares != null) ? counts.numShares : 0) || 0;
  const liked = Boolean((counts && counts.liked === true) || (socialDetail && socialDetail.liked === true));

  const out = {
    activityUrn,
    url: shareUrl,
    authorName,
    authorHandle,
    authorHeadline,
    authorUrl: actorUrl,
    connectionDegree,
    relativeTime,
    text,
    mediaKind,
    media,
    likes,
    comments,
    reposts,
    liked,
    isSponsored
  };
  if (article) out.article = article;

  if (d < 1) {
    let reshared = null;
    if (typeof updateV2['*resharedUpdate'] === 'string') {
      reshared = byUrn[updateV2['*resharedUpdate']] || null;
    } else if (updateV2.resharedUpdate && typeof updateV2.resharedUpdate === 'object') {
      reshared = updateV2.resharedUpdate;
    }
    if (reshared) {
      const parsedReshare = liExtractUpdateV2(reshared, byUrn, null, d + 1);
      if (parsedReshare && (parsedReshare.text || parsedReshare.authorName)) {
        out.resharedPost = parsedReshare;
      }
    }
  }

  if (!out.text && !out.authorName && !out.activityUrn && !out.article && !out.resharedPost) {
    return null;
  }
  return out;
}

function liWarmHeaders() {
  return {
    accept: 'application/vnd.linkedin.normalized+json+2.1',
    'x-restli-protocol-version': '2.0.0'
  };
}

function liNormalizeDomPost(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const activityUrn = liExtractActivityUrn(raw.activityUrn || raw.url || '');
  const text = liClean(raw.text);
  const authorName = liClean(raw.authorName);
  if (!text && !authorName && !activityUrn) return null;
  return {
    activityUrn,
    url: liClean(raw.url || (activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : '')),
    authorName,
    authorHandle: liNormalizeHandle(raw.authorHandle || liHandleFromUrl(raw.authorUrl || '')),
    authorHeadline: liClean(raw.authorHeadline),
    authorUrl: liCleanAuthorUrl(raw.authorUrl || ''),
    connectionDegree: liCleanDegree(raw.connectionDegree),
    relativeTime: liCleanRelativeTime(raw.relativeTime),
    text,
    mediaKind: liClean(raw.mediaKind) || 'text',
    media: Array.isArray(raw.media) ? raw.media : [],
    likes: Number(raw.likes || 0) || 0,
    comments: Number(raw.comments || 0) || 0,
    reposts: Number(raw.reposts || 0) || 0,
    liked: Boolean(raw.liked),
    isSponsored: Boolean(raw.isSponsored)
  };
}

function liUnwrapDom(payload) {
  if (!payload || typeof payload !== 'object') return {};
  if (payload.domReadback && typeof payload.domReadback === 'object') return payload.domReadback;
  if (payload.readbackDom && typeof payload.readbackDom === 'object') return payload.readbackDom;
  if (payload.dom && typeof payload.dom === 'object') return payload.dom;
  return payload;
}export function transform(envelope) {
  const mode = envelope && envelope.mode;
  const params = (envelope && envelope.params) || {};
  const postUrn = liValidPostUrn(params.postUrn);
  const rawMaxComments = params.maxComments != null ? Number(params.maxComments) : 25;
  const maxComments = Number.isFinite(rawMaxComments) ? Math.max(0, Math.min(Math.floor(rawMaxComments), 100)) : 25;

  if (mode === 'build_fetch') {
    if (!postUrn) return { ok: false, reason: 'postUrn must be a valid LinkedIn activity, ugcPost, or share URN.' };
    return {
      ok: true,
      path: '/voyager/api/feed/updates/' + encodeURIComponent(postUrn),
      method: 'GET',
      headers: liWarmHeaders()
    };
  }

  if (mode === 'project_network') {
    const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
    for (const ex of exchanges) {
      const body = ex && ex.body;
      if (!body || typeof body !== 'object') continue;
      const included = Array.isArray(body.included) ? body.included : [];
      const byUrn = liIndexIncluded(included);
      const wrapper = body.data && typeof body.data === 'object' ? body.data : null;
      let u2 = null;
      if (wrapper && typeof wrapper['*value'] === 'string' && byUrn[wrapper['*value']]) {
        u2 = byUrn[wrapper['*value']];
      }
      if (!u2) {
        u2 = included.find((inc) => inc && inc.$type === 'com.linkedin.voyager.feed.render.UpdateV2') || null;
      }
      const post = liExtractUpdateV2(u2, byUrn, wrapper, 0);
      if (!post || !postUrn || post.activityUrn !== postUrn) continue;

      const comments = [];
      const seenComment = Object.create(null);
      for (const inc of included) {
        if (comments.length >= maxComments) break;
        if (!inc || inc.$type !== 'com.linkedin.voyager.feed.Comment') continue;
        const cUrn = liClean(inc.dashEntityUrn || inc.entityUrn || '');
        const text = liTextModel(inc.commentV2 || inc.comment);
        if (!text) continue;
        if (cUrn && seenComment[cUrn]) continue;
        if (cUrn) seenComment[cUrn] = true;
        const c = inc.commenterForDashConversion || inc.commenter || {};
        const navUrl = liCleanAuthorUrl(c.navigationUrl || '');
        comments.push({
          commentUrn: cUrn,
          authorName: liTextModel(c.title),
          authorHandle: liHandleFromUrl(navUrl),
          authorHeadline: liClean(c.subtitle),
          authorUrl: navUrl,
          text,
          createdAt: typeof inc.createdTime === 'number' ? inc.createdTime : null,
          isAuthor: Boolean(c.author === true)
        });
      }
      return {
        ok: true,
        inspectedCount: 1 + comments.length,
        output: { post, comments }
      };
    }
    return { ok: false, inspectedCount: 0, output: { post: null, comments: [] } };
  }

  if (mode === 'project_dom') {
    const payload = (envelope && envelope.payload) || {};
    const post = liNormalizeDomPost(payload.post);
    if (!post || !postUrn || post.activityUrn !== postUrn) {
      return { ok: false, inspectedCount: 0, output: { post: null, comments: [] } };
    }
    const rawComments = Array.isArray(payload.comments) ? payload.comments : [];
    const comments = [];
    for (const c of rawComments) {
      if (comments.length >= maxComments) break;
      if (!c || typeof c !== 'object') continue;
      const text = liClean(c.text);
      if (!text) continue;
      comments.push({
        commentUrn: liClean(c.commentUrn),
        authorName: liClean(c.authorName),
        authorHandle: liNormalizeHandle(c.authorHandle || liHandleFromUrl(c.authorUrl || '')),
        authorHeadline: liClean(c.authorHeadline),
        authorUrl: liCleanAuthorUrl(c.authorUrl || ''),
        text,
        createdAt: typeof c.createdAt === 'number' ? c.createdAt : null,
        isAuthor: Boolean(c.isAuthor === true)
      });
    }
    return { ok: true, inspectedCount: 1 + comments.length, output: { post, comments } };
  }

  return { ok: false, reason: 'Unsupported mode ' + mode };
}
