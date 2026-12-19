const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
// Code points keep emoji intact. Drop unpaired surrogates the page can carry.
const clip = (value, limit) => typeof value !== "string" ? "" : Array.from(value.replace(/\s+/g, " ").trim())
  .filter(ch => ch.length !== 1 || ch < "\ud800" || ch > "\udfff").slice(0, limit).join("");
const digits = value => typeof value === "string" && /^\d{1,40}$/.test(value) ? value : null;
const timeMs = value => typeof value === "string" && /^\d{10,16}$/.test(value) ? Number(value) : null;
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const safeUrl = value => typeof value === "string" && value.length <= 2048 && /^https:\/\/[^\s]+$/.test(value) ? value : null;

function person(user) {
  if (!user || typeof user !== "object" || typeof user.username !== "string") return null;
  const fbid = digits(user.interop_messaging_user_fbid);
  const displayName = clip(user.full_name, 100) || null;
  if (username(user.username)) return { handle: user.username.toLowerCase(), displayName, fbid };
  // Some participants carry a name with spaces in place of an Instagram username, as in the inbox.
  // Keep them by name, without a handle, when Instagram gives their messaging ID.
  const name = displayName || clip(user.username, 100);
  return fbid && name ? { handle: null, displayName: name, fbid } : null;
}

function message(node, context) {
  if (!node || typeof node !== "object") return null;
  const messageId = typeof node.id === "string" && /^[\w.$:+/=-]{4,128}$/.test(node.id) ? node.id : null;
  const deliveredAtMs = timeMs(node.timestamp_ms);
  const senderFbid = digits(node.sender_fbid);
  if (!messageId || deliveredAtMs === null || !senderFbid) return null;
  const isFromViewer = senderFbid === context.viewerFbid;
  const content = node.content && typeof node.content === "object" ? node.content : {};
  const type = typeof content.__typename === "string" ? content.__typename : "";
  let kind = "other";
  let text = null;
  let link = null;
  if (type === "SlideMessageText" || (!type && node.content_type === "TEXT")) {
    kind = "text";
    text = clip(node.text_body ?? content.text_body, 4000) || null;
  } else if (type === "SlideMessageAdminText") {
    const fragments = Array.isArray(content.text_fragments) ? content.text_fragments : [];
    kind = content.is_reaction_action_log === true || node.content_type === "REACTION_LOG_XMAT" ? "reaction" : "other";
    text = clip(fragments.map(part => typeof part?.plaintext === "string" ? part.plaintext : "").join(""), 500) || null;
  } else if (type === "SlideMessageXMAContent") {
    const xma = content.xma && typeof content.xma === "object" ? content.xma : {};
    const url = safeUrl(xma.target_url);
    kind = "link";
    link = url ? { url, title: clip(xma.header_title_text ?? xma.xmaHeaderTitle, 200) || null } : null;
    text = clip(content.xma_text_body ?? node.text_body, 4000) || null;
  } else if (/Media|Image|Photo|Video|Audio|Voice|Sticker|Gif|Animated/i.test(type)) {
    kind = "media";
    text = clip(node.text_body, 4000) || null;
  } else {
    text = clip(node.text_body, 4000) || null;
  }
  // The inbox preview reads "sent an attachment" when a message has no text.
  if (!text) text = clip(node.igd_snippet, 300) || null;
  return {
    messageId, threadId: context.threadId, sender: isFromViewer ? context.viewerHandle : context.handles.get(senderFbid) ?? null,
    isFromViewer, kind, text, link, deliveredAtMs
  };
}

// The open thread shows bubbles without ids, senders or times. Alignment tells the viewer's own messages apart.
const reserved = new Set(["accounts", "direct", "explore", "p", "reel", "reels", "stories", "about", "legal"]);
const pageNote = "Read from the visible thread: message ids, senders and times are not shown there. " +
  "isFromViewer comes from bubble alignment and is null when the side is unclear.";

function projectPage(page, threadId, limit) {
  const path = "/direct/t/" + threadId + "/";
  if (page?.origin !== origin || page.pathname !== path) return fail("Open the requested Instagram thread.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Instagram to finish loading.");
  if (!Array.isArray(page.messages) || !page.messages.length) {
    return fail("Instagram did not load this thread's messages. Reload the thread and try again.");
  }
  if (!Array.isArray(page.references) || !page.references.every(value => value === path)) {
    return fail("Open the requested Instagram thread.");
  }
  const links = page.handles ?? [];
  if (!Array.isArray(links) || links.length > 8) return fail("Check the Instagram thread format.");
  const handles = [];
  for (const link of links) {
    const match = typeof link === "string" ? link.match(/^\/([\w.]{1,30})\/?$/) : null;
    if (!match || !username(match[1]) || reserved.has(match[1].toLowerCase())) return fail("Check the Instagram thread format.");
    if (!handles.includes(match[1].toLowerCase())) handles.push(match[1].toLowerCase());
  }
  if (page.title !== undefined && page.title !== null && typeof page.title !== "string") return fail("Check the Instagram thread format.");
  const title = clip(page.title, 200) || null;
  const messages = [];
  for (const bubble of page.messages) {
    const text = bubble && typeof bubble === "object" ? clip(bubble.text, 4000) : "";
    const side = bubble?.side ?? null;
    if (!text || (side !== null && side !== "start" && side !== "end")) return fail("Check the Instagram message format.");
    messages.push({
      messageId: null, threadId, sender: null, isFromViewer: side === null ? null : side === "end",
      kind: "text", text, link: null, deliveredAtMs: null
    });
  }
  const kept = messages.slice(-limit);
  return {
    ok: true, inspectedCount: messages.length,
    output: {
      availability: "available", source: "page", note: pageNote, threadId, url: origin + path,
      title: title || handles.join(", ") || null, isGroup: null,
      participants: handles.map(handle => ({ handle, displayName: handles.length === 1 ? title : null })),
      viewerHandle: null, count: kept.length,
      // Older messages load on scroll, so a short page does not prove the start of the thread.
      hasMore: messages.length > kept.length ? true : null, messages: kept
    }
  };
}

export function transform({ mode, params = {}, payload } = {}) {
  const threadId = digits(params.threadId);
  const limit = params.maxItems ?? 20;
  if (!threadId) return fail("Enter the numeric threadId from instagram.dm.inbox.read@1.");
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) return fail("Choose a maximum from 1 to 100 messages.");
  if (mode === "project_dom") return projectPage(payload, threadId, limit);
  if (mode !== "project_network" || !Array.isArray(payload)) return fail("Open the requested Instagram thread.");

  // The inbox prefetches nearby threads, so keep only responses for the requested key.
  let thread = null;
  let others = 0;
  const nodes = new Map();
  let more = false;
  let listed = false;
  for (const exchange of payload) {
    const candidate = exchange?.body?.data?.get_slide_thread_nullable?.as_ig_direct_thread;
    if (!candidate || typeof candidate !== "object") continue;
    if (candidate.thread_key !== threadId) {
      others += 1;
      continue;
    }
    if (!thread || (candidate.users && candidate.viewer)) thread = candidate;
    const list = candidate.slide_messages;
    if (list === undefined || list === null) continue;
    if (!Array.isArray(list.edges)) return fail("Check the Instagram message format.");
    listed = true;
    if (list.page_info?.has_next_page === true) more = true;
    for (const edge of list.edges) {
      const node = edge?.node;
      if (typeof node?.id === "string" && !nodes.has(node.id)) nodes.set(node.id, node);
      else if (typeof node?.id !== "string") return fail("Check the Instagram message format.");
    }
  }
  if (!thread) return fail(others ? "Open the requested Instagram thread." : "Wait for Instagram to load this thread.");
  if (!listed) return fail("Wait for Instagram to load this thread.");
  const viewerFbid = digits(thread.viewer?.interop_messaging_user_fbid);
  if (!viewerFbid || !Array.isArray(thread.users) || typeof thread.is_group !== "boolean") return fail("Check the Instagram thread format.");
  const people = thread.users.map(person);
  if (people.some(entry => !entry)) return fail("Check the Instagram thread format.");
  const viewerHandle = username(thread.viewer.username) ? thread.viewer.username.toLowerCase() : null;
  const handles = new Map(people.filter(entry => entry.fbid).map(entry => [entry.fbid, entry.handle]));
  const fbid = digits(thread.thread_fbid);
  const messages = [];
  for (const node of nodes.values()) {
    // Every message names its thread. A mismatch means the responses disagree.
    if (fbid && node.thread_fbid !== undefined && node.thread_fbid !== fbid) return fail("Instagram returned messages from another thread.");
    const dict = node.sender?.user_dict;
    const senderFbid = digits(node.sender_fbid);
    if (senderFbid && !handles.has(senderFbid) && senderFbid !== viewerFbid && dict && username(dict.username)) {
      handles.set(senderFbid, dict.username.toLowerCase());
    }
    const item = message(node, { threadId, viewerFbid, viewerHandle, handles });
    if (!item) return fail("Check the Instagram message format.");
    messages.push(item);
  }
  messages.sort((a, b) => a.deliveredAtMs - b.deliveredAtMs || (a.messageId < b.messageId ? -1 : 1));
  const kept = messages.slice(-limit);
  const participants = people.map(({ handle, displayName }) => ({ handle, displayName }));
  return {
    ok: true, inspectedCount: messages.length,
    output: {
      availability: "available", threadId, url: origin + "/direct/t/" + threadId + "/",
      title: clip(thread.thread_title, 200) || participants.map(entry => entry.displayName || entry.handle).join(", ") || null,
      isGroup: thread.is_group, participants, viewerHandle, count: kept.length,
      hasMore: more || messages.length > kept.length, messages: kept
    }
  };
}
