const origin = "https://web.whatsapp.com";
const fail = reason => ({ ok: false, reason });
// Code points keep emoji intact. Drop unpaired surrogates the page can carry.
const clip = (value, limit) => typeof value !== "string" ? "" : Array.from(value.replace(/[\u202a-\u202e\u2066-\u2069]/g, "").replace(/\s+/g, " ").trim())
  .filter(ch => ch.length !== 1 || ch < "\ud800" || ch > "\udfff").slice(0, limit).join("");
const isStrings = (value, max) => Array.isArray(value) && value.length <= max && value.every(item => typeof item === "string");
const pageNote = "Read from the WhatsApp Web chat list in a background tab. WhatsApp draws only the chats that fit its window and draws no more " +
  "while the tab is hidden, so a read returns the top of the list, about 20 chats, and totalCount says how many the list holds. " +
  "unreadOnly uses WhatsApp's Unread filter and archived reads the Archived list, each from its top, and the read returns to All chats. totalCount is null for the Archived list. " +
  "WhatsApp shows no chat id, so threadId is the chat title as listed. timeLabel is the list's own label, such as 9:41 AM, Yesterday or 12/3/2026. " +
  "The read opens no chat and marks nothing read. It stops when the tab is in front of the person.";
const offline = /not connected|offline|connecting|reconnect|no internet|computer not/i;

// Shared page states. A tab in front of the person or another view of the list is left alone.
function pageState(page) {
  if (["needs_sign_in", "locked", "other_session"].includes(page.availability)) {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability === "syncing") {
    return fail("WhatsApp Web is still downloading messages from the phone" +
      (Number.isInteger(page.syncProgress) ? " (" + page.syncProgress + "%)" : "") + ". Retry when it shows the chat list.");
  }
  if (page.availability === "busy") {
    return fail(page.focused === true ? "The WhatsApp tab is in front of the person. Retry when it is in the background."
      : "Close the open WhatsApp dialog and retry.");
  }
  if (page.availability === "other_view") {
    return fail(page.view === "archive" ? "WhatsApp shows the archived chats. Return to the chat list, or set archived to true."
      : page.view === "search" ? "WhatsApp shows a search. Clear it and retry."
      : page.view === "filter" ? "WhatsApp shows a filtered list. Select All and retry."
      : page.view === "no_unread_filter" ? "WhatsApp shows no Unread filter. Read without unreadOnly."
      : "WhatsApp shows another panel. Return to the chat list and retry.");
  }
  if (page.availability !== "available") return fail("Wait for WhatsApp to load the chat list.");
  if (page.focused !== false) return fail("Check the WhatsApp chat list format.");
  return null;
}

// Status icons sit before the preview of the person's own message. Check failure and pending before read.
function statusOf(icons) {
  for (const name of icons) {
    if (/fail|error|alert/i.test(name)) return "failed";
    if (/clock|pending|(^|[-_])time$/i.test(name)) return "pending";
    if (/(^|[-_])read$|dblcheck-ack/i.test(name)) return "read";
    if (/dblcheck|delivered|double/i.test(name)) return "delivered";
    if (/(^|[-_])(check|sent)$/i.test(name)) return "sent";
  }
  return null;
}

// Media and other messages show an icon before a placeholder such as Photo or Voice message.
function kindOf(icons) {
  const rules = [
    ["call", /call|missed|voip/i], ["video", /video/i], ["gif", /gif/i], ["photo", /image|photo|camera/i],
    ["voice", /ptt|mic|voice/i], ["audio", /audio|music|headphone/i], ["sticker", /sticker/i],
    ["document", /document|(^|[-_])doc|file|pdf/i], ["location", /location|map|pin-drop/i],
    ["contact", /vcard|contact|person/i], ["poll", /poll/i], ["event", /event|calendar/i],
    ["deleted", /revoke|recall|delete|block/i], ["system", /key|lock|security|shield|info/i]
  ];
  for (const name of icons) {
    const rule = rules.find(([, pattern]) => pattern.test(name));
    if (rule) return rule[0];
  }
  return icons.length ? "other" : null;
}

function badgeOf(row) {
  const counted = row.labels.map(label => label.match(/^(\d[\d,.]*)\s+unread/i)?.[1]).find(Boolean) ??
    (typeof row.badge === "string" && /^\d[\d,.]*$/.test(row.badge) ? row.badge : null);
  if (typeof row.badge === "string" && row.badge && !/^\d[\d,.]*\+?$/.test(row.badge)) return null;
  const mentioned = row.labels.some(label => /mention/i.test(label)) || row.rowIcons.some(name => /mention|at-sign/i.test(name));
  const unread = row.badge !== null || mentioned || row.labels.some(label => /unread/i.test(label));
  const count = counted ? Number(counted.replace(/[,.]/g, "")) : null;
  return {
    unread, mentioned,
    // A chat the person marked unread shows a badge without a number.
    unreadCount: unread ? (Number.isSafeInteger(count) ? count : null) : 0
  };
}

function project(row, archived) {
  if (!row || typeof row !== "object") return null;
  if (!isStrings(row.labels, 12) || !isStrings(row.icons, 24) || !isStrings(row.rowIcons, 24)) return null;
  if (row.badge !== null && typeof row.badge !== "string") return null;
  if (typeof row.subgroup !== "boolean") return null;
  for (const key of ["timeLabel", "community", "sender", "text", "subtype"]) {
    if (row[key] !== null && row[key] !== undefined && typeof row[key] !== "string") return null;
  }
  if (row.subtype !== null && row.subtype !== undefined && !/^subtype-[a-z0-9_-]{1,56}$/i.test(row.subtype)) return null;
  const title = clip(row.title, 200);
  if (!title) return null;
  const badge = badgeOf(row);
  if (!badge) return null;
  const status = statusOf(row.icons);
  const contentIcons = row.icons.filter(name => statusOf([name]) === null);
  const shownSender = clip(row.sender, 100) || null;
  const isFromViewer = status !== null || (shownSender !== null && /^you$/i.test(shownSender));
  const text = clip(row.text, 1000) || null;
  const kind = row.subtype ? "system" : kindOf(contentIcons) ?? (text ? "text" : null);
  const group = row.subgroup || Boolean(clip(row.community, 200)) || (shownSender !== null && !isFromViewer) ? true : null;
  const lastMessage = text === null && kind === null ? null : {
    messageId: null, threadId: title,
    sender: isFromViewer || kind === "system" ? null : shownSender ?? (group ? null : title),
    isFromViewer: kind === "system" ? null : isFromViewer, kind, text, status, deliveredAtMs: null,
    readByRecipient: status === "read" ? true : status === "sent" || status === "delivered" || status === "pending" ? false : null
  };
  return {
    threadId: title, title, url: origin + "/", isGroup: group, community: clip(row.community, 200) || null, archived,
    participants: [], lastMessage, timeLabel: clip(row.timeLabel, 40) || null, lastActivityMs: null,
    unread: badge.unread, unreadCount: badge.unreadCount, mentioned: badge.mentioned,
    muted: row.labels.some(label => /muted/i.test(label)) || row.rowIcons.some(name => /notifications-off|mute/i.test(name)),
    pinned: row.labels.some(label => /pinned/i.test(label)) || row.rowIcons.some(name => /push-pin|(^|[-_])pin(ned)?$/i.test(name)),
    favorite: row.labels.some(label => /starred|favou?rite/i.test(label))
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const limit = params.maxItems ?? 20;
  const unreadOnly = params.unreadOnly ?? false;
  const archived = params.archived ?? false;
  if (!Number.isInteger(limit) || limit < 1 || limit > 50) return fail("Choose a maximum from 1 to 50 chats.");
  if (typeof unreadOnly !== "boolean") return fail("Set unreadOnly to true or false.");
  if (typeof archived !== "boolean") return fail("Set archived to true or false.");
  if (mode !== "project_dom" || page?.origin !== origin || page.pathname !== "/") {
    return fail("Open WhatsApp Web at web.whatsapp.com.");
  }
  const state = pageState(page);
  if (state) return state;
  const list = archived ? "archived" : unreadOnly ? "unread" : "chats";
  if (page.list !== list || !Array.isArray(page.rows) || page.rows.length > 200) return fail("Check the WhatsApp chat list format.");
  for (const key of ["total", "archivedUnread"]) {
    if (page[key] !== null && !(Number.isSafeInteger(page[key]) && page[key] >= 0)) return fail("Check the WhatsApp chat list format.");
  }
  if (page.notice !== null && page.notice !== undefined && typeof page.notice !== "string") return fail("Check the WhatsApp chat list format.");
  if (page.viewRestored !== undefined && typeof page.viewRestored !== "boolean") return fail("Check the WhatsApp chat list format.");
  const seen = new Set();
  const found = [];
  for (const [index, row] of page.rows.entries()) {
    const item = project(row, archived);
    if (!item) return fail("Check the WhatsApp chat list format.");
    // Rows keep their list position while WhatsApp reuses them, so a position read twice is one chat.
    const position = Number.isSafeInteger(row.index) ? row.index : null;
    if (position !== null && seen.has(position)) continue;
    if (position !== null) seen.add(position);
    found.push({ item, order: typeof row.top === "number" && Number.isFinite(row.top) ? row.top : null, index });
  }
  if (found.every(entry => entry.order !== null)) found.sort((a, b) => a.order - b.order || a.index - b.index);
  // Rows above the first one drawn are out of reach, so a list scrolled down cannot start a read.
  if (seen.size && !seen.has(0)) return fail("WhatsApp shows the chat list scrolled down. Scroll it to the top and retry.");
  const all = found.map(entry => entry.item);
  const titles = new Map();
  for (const item of all) titles.set(item.title, (titles.get(item.title) ?? 0) + 1);
  for (const item of all) if (titles.get(item.title) > 1) item.sharedTitle = true;
  // Keep only rows that show something unread, in case the filter list lags behind a chat read elsewhere.
  const filtered = unreadOnly ? all.filter(item => item.unread) : all;
  const items = filtered.slice(0, limit);
  const total = page.total ?? null;
  const more = filtered.length > items.length;
  const hasMore = more ? true : total !== null ? total > all.length : null;
  const notice = clip(page.notice, 200) || null;
  return {
    ok: true, inspectedCount: all.length,
    output: {
      availability: "available", source: "page", note: pageNote, list, unreadOnly, archived, count: items.length,
      totalCount: total, shownCount: all.length, archivedUnreadCount: page.archivedUnread ?? null,
      connectionNotice: notice && offline.test(notice) ? notice : null,
      // False when the tab did not return to All chats, so the next read reports another view.
      viewRestored: page.viewRestored !== false,
      hasMore, nextCursor: null, items
    }
  };
}
