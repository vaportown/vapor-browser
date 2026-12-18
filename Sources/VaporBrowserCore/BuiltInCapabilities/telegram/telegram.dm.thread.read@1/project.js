const origin = "https://web.telegram.org";
const fail = reason => ({ ok: false, reason });
// Code points keep emoji intact. Drop unpaired surrogates the page can carry.
const clip = (value, limit) => typeof value !== "string" ? "" : Array.from(value.replace(/\s+/g, " ").trim())
  .filter(ch => ch.length !== 1 || ch < "\ud800" || ch > "\udfff").slice(0, limit).join("");
const peerId = value => typeof value === "string" && /^-?\d{1,20}$/.test(value) ? value : null;
const pageNote = "Read from Telegram's Quick Preview in a background tab, which marks nothing read and sends no read receipt. " +
  "The read stops when the tab is in front of the person, and it refuses forum and community chats, which open only as a normal chat. " +
  "Exact times are not shown in the preview: dateLabel and timeLabel are the page's own labels. " +
  "Telegram loads older messages only in a visible window, so this read reaches the messages it loads first.";

function peerType(id) {
  if (!id.startsWith("-")) return "user";
  return /^-100\d{4,}$/.test(id) ? "channel" : "chat";
}

// Content classes come from Telegram's message renderer. Order matters: a captioned photo also has text.
function kindOf(classes, service) {
  if (service) return "service";
  const has = name => classes.includes(name);
  if (has("poll")) return "poll";
  if (has("voice")) return "voice";
  if (has("audio")) return "audio";
  if (has("video") || has("round")) return "video";
  if (has("contact")) return "contact";
  if (has("giveaway") || has("gift") || has("invoice")) return "other";
  if (has("story")) return "story";
  if (has("media")) return "media";
  if (has("document")) return "document";
  if (has("custom-shape")) return "sticker";
  if (has("web-page")) return "link";
  if (has("text")) return "text";
  return "other";
}

function message(raw, context) {
  if (!raw || typeof raw !== "object" || typeof raw.id !== "string" || !/^\d{1,12}$/.test(raw.id)) return null;
  if (typeof raw.service !== "boolean" || typeof raw.own !== "boolean" || typeof raw.edited !== "boolean" ||
      typeof raw.forwarded !== "boolean" || typeof raw.text !== "string" || !Array.isArray(raw.contentClasses) ||
      !raw.contentClasses.every(name => typeof name === "string")) return null;
  for (const key of ["senderId", "senderName", "link", "dateLabel", "timeLabel"]) {
    if (raw[key] !== null && raw[key] !== undefined && typeof raw[key] !== "string") return null;
  }
  if (raw.senderId && !peerId(raw.senderId)) return null;
  const link = typeof raw.link === "string" && raw.link.length <= 2048 && /^https?:\/\/[^\s]+$/.test(raw.link) ? raw.link : null;
  let sender = null;
  let senderId = null;
  if (!raw.own && !raw.service) {
    if (context.type === "user") {
      sender = context.title;
      senderId = context.threadId;
    } else {
      sender = clip(raw.senderName, 100) || null;
      senderId = peerId(raw.senderId);
    }
  }
  return {
    messageId: raw.id, threadId: context.threadId, sender, senderId, isFromViewer: raw.service ? null : raw.own,
    kind: kindOf(raw.contentClasses, raw.service), text: clip(raw.text, 4000) || null, link,
    forwarded: raw.forwarded, edited: raw.edited,
    dateLabel: clip(raw.dateLabel, 60) || null, timeLabel: clip(raw.timeLabel, 40) || null, deliveredAtMs: null
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const threadId = typeof params.threadId === "string" ? params.threadId.trim() : "";
  const limit = params.maxItems ?? 20;
  const cursor = params.cursor ?? null;
  if (!peerId(threadId)) return fail("Enter the numeric threadId from telegram.dm.inbox.read@1.");
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) return fail("Choose a maximum from 1 to 100 messages.");
  if (cursor !== null && (typeof cursor !== "string" || !/^before:\d{1,12}$/.test(cursor))) {
    return fail("Use a cursor returned by telegram.dm.thread.read@1.");
  }
  if (mode !== "project_dom" || page?.origin !== origin || page.pathname !== "/a/") {
    return fail("Open the Telegram Web chat list at web.telegram.org/a/.");
  }
  if (typeof page.requestedThreadId !== "string" || page.requestedThreadId !== threadId) return fail("Open the requested Telegram chat.");
  if (page.availability === "needs_sign_in" || page.availability === "locked") {
    return { ok: true, inspectedCount: 0, output: { availability: page.availability } };
  }
  if (page.availability === "busy") {
    return fail(page.focused === true ? "The Telegram tab is in front of the person. Retry when it is in the background."
      : "Close the open Telegram dialog and retry.");
  }
  if (page.availability === "other_view") {
    return fail(page.view === "archive" ? "Telegram shows the archived chats. Return to the chat list and retry."
      : page.view === "search" ? "Telegram shows its search panel. Close it and retry."
      : page.view === "folder" ? "Telegram shows a chat folder. Select All chats and retry."
      : "Telegram shows another panel. Return to the chat list and retry.");
  }
  if (page.availability !== "available") return fail("Wait for Telegram to load the chat list.");
  if (page.focused !== false || page.view !== "chats") return fail("Check the Telegram chat format.");
  if (page.viewerId !== null && page.viewerId !== undefined && !(typeof page.viewerId === "string" && /^\d{1,20}$/.test(page.viewerId))) {
    return fail("Check the Telegram chat format.");
  }
  if (page.listed !== true) {
    return fail("Telegram did not list this chat among the All chats it loaded. Archived chats are not read. " +
      "Check the threadId from telegram.dm.inbox.read@1.");
  }
  const row = page.row;
  if (!row || typeof row !== "object" || typeof row.private !== "boolean" || typeof row.title !== "string") {
    return fail("Check the Telegram chat format.");
  }
  if (row.forum === true || row.community === true) {
    return fail("Telegram forum and community chats open only as a normal chat, which can mark messages read. Read them in Telegram.");
  }
  const type = peerType(threadId);
  if (row.private !== (type === "user")) return fail("Check the Telegram chat format.");
  if (page.openedNormally === true) {
    return fail(page.restored === true
      ? "Telegram opened this chat normally instead of in Quick Preview, which can mark it read. The read closed it again without reading."
      : "Telegram opened this chat normally instead of in Quick Preview, which can mark it read. Close it in Telegram.");
  }
  if (page.opened !== true) return fail("Telegram did not open a preview of this chat. Reload the page and try again.");
  for (const key of ["listKey", "headerPeer", "headerTitle"]) {
    if (page[key] !== null && typeof page[key] !== "string") return fail("Check the Telegram chat format.");
  }
  // The message list key names the previewed chat. A channel's direct messages show the channel in the header,
  // so the header decides only when the list has no key.
  if (page.listKey !== null ? !page.listKey.startsWith(threadId + "_") : page.headerPeer !== threadId) {
    return fail("Telegram previewed a different chat.");
  }
  if (!Array.isArray(page.messages) || page.messages.length > 300) return fail("Check the Telegram message format.");
  if (!page.messages.length) return fail("Telegram did not load this chat's messages. Reload the page and try again.");
  const title = clip(page.headerTitle, 200) || clip(row.title, 200) || null;
  const context = { threadId, type, title };
  const byId = new Map();
  for (const raw of page.messages) {
    const item = message(raw, context);
    if (!item) return fail("Check the Telegram message format.");
    byId.set(item.messageId, item);
  }
  // Message ids grow within a chat, so they order the thread oldest first.
  const all = Array.from(byId.values()).sort((a, b) => Number(a.messageId) - Number(b.messageId));
  const before = cursor ? Number(cursor.slice(7)) : null;
  const older = before === null ? all : all.filter(item => Number(item.messageId) < before);
  if (before !== null && !older.length) {
    return fail("The Telegram preview loaded no messages older than this cursor.");
  }
  const kept = older.slice(-limit);
  const more = older.length > kept.length;
  return {
    ok: true, inspectedCount: all.length,
    output: {
      availability: "available", source: "page", note: pageNote, viewerId: page.viewerId ?? null, threadId, url: origin + "/a/#" + threadId,
      title, peerType: type, isGroup: type === "user" ? false : type === "chat" ? true : null, participants: [],
      count: kept.length,
      // A short window does not prove the start of the chat.
      hasMore: more ? true : null, nextCursor: more ? "before:" + kept[0].messageId : null, messages: kept
    }
  };
}
