const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const tabs = ["primary", "general", "requests"];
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
  // Some participants carry a name with spaces in place of an Instagram username.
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

function tabOf(thread) {
  if (thread.system_folder === "PENDING") return "requests";
  if (thread.system_folder !== "INBOX") return "other";
  if (thread.folder === "PRIMARY") return "primary";
  if (thread.folder === "GENERAL") return "general";
  return "other";
}

// Partial nodes from live updates carry only an ID and read receipts. Full nodes name the folder.
function project(thread) {
  const threadId = digits(thread.thread_key);
  const viewerFbid = digits(thread.viewer?.interop_messaging_user_fbid);
  if (!threadId || !viewerFbid || !Array.isArray(thread.users) || typeof thread.is_group !== "boolean") return null;
  const lastActivityMs = timeMs(thread.last_activity_timestamp_ms);
  if (lastActivityMs === null) return null;
  const people = thread.users.map(person);
  if (people.some(entry => !entry)) return null;
  const handles = new Map(people.filter(entry => entry.fbid).map(entry => [entry.fbid, entry.handle]));
  const edges = thread.slide_messages?.edges;
  if (edges !== undefined && !Array.isArray(edges)) return null;
  const latest = Array.isArray(edges) && edges.length ? message(edges[0]?.node, { threadId, viewerFbid, viewerHandle: null, handles }) : null;
  if (Array.isArray(edges) && edges.length && !latest) return null;
  const receipts = Array.isArray(thread.slide_read_receipts) ? thread.slide_read_receipts : [];
  const own = receipts.find(entry => entry?.participant_fbid === viewerFbid);
  const watermark = own ? timeMs(own.watermark_timestamp_ms) : null;
  const pending = latest ? !latest.isFromViewer && (watermark === null || latest.deliveredAtMs > watermark)
    : watermark === null || lastActivityMs > watermark;
  const participants = people.map(({ handle, displayName }) => ({ handle, displayName }));
  const title = clip(thread.thread_title, 200) || participants.map(entry => entry.displayName || entry.handle).join(", ") || null;
  return {
    threadId, url: origin + "/direct/t/" + threadId + "/", title, isGroup: thread.is_group, participants,
    lastMessage: latest, lastActivityMs, unread: thread.marked_as_unread === true || pending, muted: thread.is_muted === true
  };
}

// The visible thread list has no thread links, so the page fallback cannot name threads.
const timeLabel = /^(?:now|just now|yesterday|\d{1,3}\s?(?:s|m|h|d|w|y|sec|secs|min|mins|hr|hrs|hour|hours|day|days|wk|wks|week|weeks|yr|yrs|year|years)(?:\s+ago)?)$/i;
const pageNote = "Read from the visible thread list: threadId, participants and times are not shown there. " +
  "Use the network read for thread ids.";

function projectPage(page, tab, limit, unreadOnly) {
  if (page?.origin !== origin) return fail("Use the Instagram inbox.");
  if (page.availability === "needs_sign_in" || page.availability === "unavailable") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability !== "available") return fail("Wait for Instagram to finish loading.");
  if (page.pathname !== (tab === "requests" ? "/direct/requests/" : "/direct/inbox/")) {
    return fail("Open the requested Instagram inbox tab.");
  }
  if (!Array.isArray(page.rows)) return fail("Instagram did not load the thread list. Reload the inbox and try again.");
  const path = page.pathname;
  if (!Array.isArray(page.references) || !page.references.every(value => value === path)) {
    return fail("Open the requested Instagram inbox tab.");
  }
  const selected = typeof page.selectedTab === "string" ? clip(page.selectedTab, 40).toLowerCase() : null;
  if (page.selectedTab !== null && page.selectedTab !== undefined && typeof page.selectedTab !== "string") {
    return fail("Check the Instagram inbox format.");
  }
  // Accounts without folders show one list, which is the primary tab.
  if ((tab === "general" && selected !== "general") || (tab === "primary" && selected && selected !== "primary")) {
    return fail("Instagram showed a different inbox tab.");
  }
  const found = [];
  for (const row of page.rows) {
    if (!row || typeof row !== "object" || !Array.isArray(row.texts) || typeof row.unread !== "boolean" ||
      !row.texts.length || row.texts.length > 24 || !row.texts.every(text => typeof text === "string")) {
      return fail("Check the Instagram inbox format.");
    }
    const parts = row.texts.flatMap(text => clip(text, 600).split(/\s+·\s+|^·\s*|\s*·$/))
      .map(text => text.trim()).filter(text => text && text !== "·");
    const marked = parts.some(text => /^unread$/i.test(text));
    const shown = parts.filter(text => !/^unread$/i.test(text));
    // Buttons without a time label are notes, folders or account controls, not threads.
    if (shown.length < 2 || !timeLabel.test(shown[shown.length - 1])) continue;
    const title = clip(shown[0], 200);
    const snippet = clip(shown.slice(1, -1).join(" · "), 300) || null;
    found.push({
      threadId: null, url: null, title, isGroup: null, participants: [], snippet,
      timeLabel: shown[shown.length - 1], lastMessage: null, lastActivityMs: null,
      unread: row.unread || marked, muted: null
    });
  }
  if (!found.length) return fail("Instagram did not load the thread list. Reload the inbox and try again.");
  const filtered = unreadOnly ? found.filter(item => item.unread) : found;
  const items = filtered.slice(0, limit);
  return {
    ok: true, inspectedCount: page.rows.length,
    output: {
      availability: "available", source: "page", note: pageNote, tab, unreadOnly, count: items.length,
      // The list loads more threads as it scrolls, so a short page does not prove the end.
      hasMore: filtered.length > items.length ? true : null, items
    }
  };
}

export function transform({ mode, params = {}, payload } = {}) {
  const tab = params.tab ?? "primary";
  const limit = params.maxItems ?? 20;
  const unreadOnly = params.unreadOnly ?? false;
  if (!tabs.includes(tab)) return fail("Choose the primary, general, or requests tab.");
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) return fail("Choose a maximum from 1 to 100 threads.");
  if (typeof unreadOnly !== "boolean") return fail("Set unreadOnly to true or false.");
  if (mode === "project_dom") return projectPage(payload, tab, limit, unreadOnly);
  if (mode !== "project_network" || !Array.isArray(payload)) return fail("Use the Instagram inbox.");

  const containers = [];
  for (const exchange of payload) {
    const data = exchange?.body?.data;
    if (!data || typeof data !== "object") continue;
    for (const [root, refetch] of [[data.get_slide_mailbox_for_iris_subscription, false], [data.fetch__SlideMailbox, true]]) {
      if (!root || typeof root !== "object") continue;
      for (const key of ["threads_by_folder", "threads_by_system_folder_and_ig_inbox_folder"]) {
        const list = root[key];
        if (list === undefined || list === null) continue;
        if (!Array.isArray(list.edges)) return fail("Check the Instagram inbox format.");
        containers.push({ list, refetch });
      }
    }
  }
  if (!containers.length) return fail("Wait for Instagram to load the inbox.");

  const byId = new Map();
  const seenTabs = new Set();
  // A scrolled read sees each page. Earlier pages say more follow; the last page says whether the list ended.
  let more = false;
  let ended = false;
  for (const { list } of containers) {
    let matched = false;
    for (const edge of list.edges) {
      const thread = edge?.node?.as_ig_direct_thread;
      if (!thread || typeof thread !== "object" || typeof thread.system_folder !== "string") continue;
      const folder = tabOf(thread);
      seenTabs.add(folder);
      if (folder !== tab) continue;
      const item = project(thread);
      if (!item) return fail("Check the Instagram inbox format.");
      matched = true;
      const prior = byId.get(item.threadId);
      if (!prior || item.lastActivityMs >= prior.lastActivityMs) byId.set(item.threadId, item);
    }
    if (matched && list.page_info?.has_next_page === true) more = true;
    if (matched && list.page_info?.has_next_page === false) ended = true;
  }

  if (!byId.size) {
    // A General refetch can return an empty folder. Other empty lists must come from a page without other folders.
    const empty = containers.some(({ list, refetch }) => list.edges.length === 0 && list.page_info?.has_next_page === false &&
      (tab === "general" ? refetch : !seenTabs.size));
    if (!empty) return fail(seenTabs.size ? "Instagram showed a different inbox tab." : "Wait for Instagram to load the inbox.");
  }
  const sorted = Array.from(byId.values()).sort((a, b) => b.lastActivityMs - a.lastActivityMs);
  const filtered = unreadOnly ? sorted.filter(item => item.unread) : sorted;
  const items = filtered.slice(0, limit);
  return {
    ok: true, inspectedCount: byId.size,
    output: {
      availability: "available", tab, unreadOnly, count: items.length,
      hasMore: (more && !ended) || filtered.length > items.length, items
    }
  };
}
