function truncatePreview(text, maxLen) {
  const s = String(text || '').replace(/\s+/g, ' ').trim();
  return s.length <= maxLen ? s : (s.slice(0, maxLen - 1) + '…');
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== 'object') {
    return { ok: false, reason: 'invalid_envelope' };
  }
  const mode = envelope.mode;
  const params = envelope.params || {};
  const payload = envelope.payload || {};

  if (mode === 'verify_preflight') {
    const dom = (payload && typeof payload.dom === 'object' && payload.dom) ? payload.dom : payload;
    const rawPosts = params.posts;
    if (!Array.isArray(rawPosts)) {
      return { ok: false, reason: 'Parameter posts must be a JSON string array containing 2 to 25 posts.' };
    }
    if (rawPosts.length < 2 || rawPosts.length > 25) {
      return {
        ok: false,
        reason: 'An X thread requires between 2 and 25 posts (got ' + rawPosts.length + '). Use x.post.create@1 for a single post.'
      };
    }
    const cleaned = [];
    for (let i = 0; i < rawPosts.length; i += 1) {
      if (typeof rawPosts[i] !== 'string') {
        return { ok: false, reason: 'Thread post #' + (i + 1) + ' must be a string.' };
      }
      const trimmed = rawPosts[i].trim();
      if (!trimmed) {
        return { ok: false, reason: 'Thread post #' + (i + 1) + ' cannot be empty.' };
      }
      if (trimmed.length > 4000) {
        return {
          ok: false,
          reason: 'Thread post #' + (i + 1) + ' exceeds the 4,000-character safety limit (' + trimmed.length + ' chars).'
        };
      }
      cleaned.push(trimmed);
    }

    if (dom.sideNavPostButtonPresent !== true) {
      return { ok: false, reason: 'X navigation composer button (SideNav_NewTweet_Button) was not found on /home.' };
    }

    const firstPreview = truncatePreview(cleaned[0], 72);
    const lastPreview = truncatePreview(cleaned[cleaned.length - 1], 72);
    return {
      ok: true,
      resolved: { posts: cleaned },
      summaryDetail: 'Publish ' + cleaned.length + '-post thread: 1) "' + firstPreview + '" ... ' + cleaned.length + ') "' + lastPreview + '"'
    };
  }

  if (mode === 'verify_readback') {
    const dom = (payload && (payload.domReadback || payload.dom)) || payload || {};
    const posts = Array.isArray(params.posts) ? params.posts : [];
    const postCount = posts.length;
    const composerError = String(dom.composerError || '').trim();
    if (composerError) {
      return {
        status: 'absent',
        output: null,
        reason: 'X rejected the thread: ' + composerError
      };
    }
    const toastStatusUrl = String(dom.toastStatusUrl || '').trim();
    const matchingPermalink = String(dom.matchingPermalink || '').trim();
    const matchingArticleId = String(dom.matchingArticleId || '').trim();
    const toastText = String(dom.toastText || '').trim();
    const modalStillOpen = dom.modalStillOpen === true;

    const statusUrl = toastStatusUrl || matchingPermalink || '';
    const idFromUrl = (() => {
      const m = statusUrl.match(/\/status\/(\d+)/);
      return m ? m[1] : matchingArticleId;
    })();

    if (statusUrl || matchingArticleId) {
      return {
        status: 'applied',
        output: {
          postCount,
          tweetId: idFromUrl || null,
          permalink: statusUrl || null,
          toastText: toastText || null
        }
      };
    }

    if (/\byour posts? (?:was|were) sent\b/i.test(toastText) && !modalStillOpen) {
      return {
        status: 'applied',
        output: {
          postCount,
          tweetId: null,
          permalink: null,
          toastText
        }
      };
    }

    if (modalStillOpen) {
      return {
        status: 'absent',
        output: null,
        reason: 'X thread composer modal remained open after clicking Post all.'
      };
    }

    return {
      status: 'unknown',
      output: null,
      reason: 'X thread composer closed, but neither a confirmation toast nor a matching timeline post was observed.'
    };
  }

  return { ok: false, reason: 'unsupported_mode' };
}
