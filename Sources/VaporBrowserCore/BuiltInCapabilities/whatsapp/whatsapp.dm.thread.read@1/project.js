const origin = "https://web.whatsapp.com";
const fail = reason => ({ ok: false, reason });
// Code points keep emoji intact. Drop unpaired surrogates the page can carry.
const clip = (value, limit) => typeof value !== "string" ? "" : Array.from(value.replace(/[\u202a-\u202e\u2066-\u2069]/g, "").replace(/\s+/g, " ").trim())
  .filter(ch => ch.length !== 1 || ch < "\ud800" || ch > "\udfff").slice(0, limit).join("");
const isStrings = (value, max) => Array.isArray(value) && value.length <= max && value.every(item => typeof item === "string");
const pageNote = "Read from WhatsApp Web in a background tab. The read opens a chat only when the chat list shows nothing unread in it, " +
  "so opening it marks nothing read and sends no read receipt, and it closes the chat afterwards. WhatsApp marks messages that arrive " +
  "while a chat is open read only in a focused window, and the read stops when the tab is in front of the person. " +
  "It reaches chats WhatsApp draws at the top of the chat list or the Archived list, about 20 each. " +
  "dateLabel and timeLabel are the page's own labels. WhatsApp loads older messages only in a visible window, so this read reaches the messages it shows first.";

// Status icons sit in the time line of the person's own messages. Check failure and pending before read.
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

// Media messages carry testids and icons from WhatsApp's renderer. Captioned media also has text.
function kindOf(raw) {
  const names = raw.testids.concat(raw.bodyIcons).filter(name => !/^tail-(in|out)$/.test(name));
  const rules = [
    ["deleted", /revoke|recall|deleted/i], ["poll", /poll/i], ["voice", /ptt|voice/i], ["audio", /audio/i],
    ["video", /video/i], ["gif", /gif/i], ["sticker", /sticker/i], ["location", /location|map/i],
    ["contact", /vcard|contact/i], ["document", /document|(^|[-_])doc(-|$)|file|pdf/i], ["event", /event|calendar/i],
    ["call", /call|voip/i], ["link", /link-preview/i], ["photo", /image|photo|media/i]
  ];
  for (const [kind, pattern] of rules) if (names.some(name => pattern.test(name))) return kind;
  if (raw.media) return "photo";
  if (raw.link) return "link";
  return raw.text ? "text" : "other";
}

// The copy line before a text message reads "[9:41 AM, 12/3/2026] Name: ".
function plainOf(value) {
  const match = typeof value === "string" ? value.match(/^\[([^,\]]{1,20}),\s*([^\]]{1,40})\]\s*(.*?):\s*$/) : null;
  return match ? { time: clip(match[1], 40), date: clip(match[2], 60), sender: clip(match[3], 100) || null } : null;
}

// The tail marks the first bubble of a run, and the bubble's side marks the rest. A status shows only on the person's own messages.
function isOwn(raw) {
  if (raw.service) return false;
  if (raw.own || raw.incoming) return raw.own;
  if (raw.side === "right" || raw.side === "left") return raw.side === "right";
  return isStrings(raw.metaIcons, 24) && statusOf(raw.metaIcons) !== null;
}

function message(raw, context) {
  if (!raw || typeof raw !== "object" || typeof raw.id !== "string" || !/^[A-Za-z0-9@._:-]{4,200}$/.test(raw.id)) return null;
  for (const key of ["service", "own", "incoming", "media", "forwarded"]) if (typeof raw[key] !== "boolean") return null;
  if (typeof raw.text !== "string" || typeof raw.metaText !== "string" || typeof raw.plain !== "string") return null;
  if (!isStrings(raw.metaIcons, 24) || !isStrings(raw.bodyIcons, 24) || !isStrings(raw.testids, 24)) return null;
  if (raw.side !== null && raw.side !== undefined && raw.side !== "left" && raw.side !== "right") return null;
  for (const key of ["link", "dateLabel"]) {
    if (raw[key] !== null && raw[key] !== undefined && typeof raw[key] !== "string") return null;
  }
  const link = typeof raw.link === "string" && raw.link.length <= 2048 && /^https?:\/\/[^\s]+$/.test(raw.link) ? raw.link : null;
  const plain = plainOf(raw.plain);
  const status = raw.service ? null : statusOf(raw.metaIcons);
  const own = isOwn(raw);
  const time = raw.metaText.match(/\d{1,2}[:.]\d{2}(?:\s?[AaPp]\.?\s?[Mm]\.?)?/)?.[0] ?? null;
  let sender = null;
  if (!own && !raw.service) sender = plain?.sender ?? (context.isGroup ? null : context.title);
  return {
    messageId: raw.id, threadId: context.threadId, sender, isFromViewer: raw.service ? null : own,
    kind: raw.service ? "system" : kindOf({ ...raw, link }), text: clip(raw.text, 4000) || null, link,
    forwarded: raw.forwarded,
    edited: /edited/i.test(raw.metaText),
    dateLabel: clip(raw.dateLabel, 60) || plain?.date || null, timeLabel: plain?.time ?? time,
    status: own ? status : null, deliveredAtMs: null
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const threadId = typeof params.threadId === "string" ? clip(params.threadId, 300) : "";
  const limit = params.maxItems ?? 20;
  const cursor = params.cursor ?? null;
  const archived = params.archived ?? false;
  if (!threadId || threadId.length > 200) return fail("Enter the threadId, the chat title, from whatsapp.dm.inbox.read@1.");
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) return fail("Choose a maximum from 1 to 100 messages.");
  if (typeof archived !== "boolean") return fail("Set archived to true or false.");
  if (cursor !== null && (typeof cursor !== "string" || !/^before:[A-Za-z0-9@._:-]{4,200}$/.test(cursor))) {
    return fail("Use a cursor returned by whatsapp.dm.thread.read@1.");
  }
  if (mode !== "project_dom" || page?.origin !== origin || page.pathname !== "/") {
    return fail("Open WhatsApp Web at web.whatsapp.com.");
  }
  if (typeof page.requestedThreadId !== "string" || page.requestedThreadId !== threadId) return fail("Open the requested WhatsApp chat.");
  // A chat left open marks new messages read once the person focuses the tab, so this outranks every other result.
  if (page.restored === false) {
    return fail("WhatsApp kept the chat open after the read. Close it in WhatsApp before bringing the tab to the front, or new messages will be marked read.");
  }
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
      : page.view === "chat_open" ? "WhatsApp has a chat open in this tab. Close it and retry."
      : "WhatsApp shows another panel. Return to the chat list and retry.");
  }
  if (page.availability !== "available") return fail("Wait for WhatsApp to load the chat list.");
  if (page.opened === true && page.restored !== true) return fail("Check the WhatsApp chat format.");
  if (page.focused !== false || page.list !== (archived ? "archived" : "chats")) return fail("Check the WhatsApp chat format.");
  if (page.shared === true) {
    return fail("More than one WhatsApp chat shows this title, so the read cannot tell them apart. Read it in WhatsApp.");
  }
  if (page.listed !== true) {
    return fail("WhatsApp did not show this chat among the chats it draws at the top of the " + (archived ? "Archived list" : "chat list") +
      " in a background tab. Check the threadId from whatsapp.dm.inbox.read@1" + (archived ? "." : ", or set archived to true for an archived chat."));
  }
  if (page.unread === true) {
    return fail("This WhatsApp chat has unread messages. Opening it marks them read and sends read receipts, so the read leaves it closed. " +
      "Read its latest message from whatsapp.dm.inbox.read@1.");
  }
  if (page.opened !== true) return fail("WhatsApp did not open this chat. Reload the page and try again.");
  if (page.openedTitle !== threadId) return fail("WhatsApp opened a different chat.");
  const row = page.row;
  if (!row || typeof row !== "object" || typeof row.subgroup !== "boolean" || (row.community !== null && typeof row.community !== "string") ||
      (row.sender !== null && row.sender !== undefined && typeof row.sender !== "string")) {
    return fail("Check the WhatsApp chat format.");
  }
  if (!Array.isArray(page.messages) || page.messages.length > 300) return fail("Check the WhatsApp message format.");
  const title = threadId;
  // Two different senders mark a group. One sender may be the person the chat is with under another name.
  const named = new Set(page.messages.filter(raw => raw && typeof raw === "object" && !isOwn(raw)).map(raw => plainOf(raw.plain)?.sender).filter(Boolean));
  const rowSender = typeof row.sender === "string" && row.sender && !/^you$/i.test(row.sender);
  const isGroup = row.subgroup || Boolean(row.community) || rowSender || named.size > 1 ? true : null;
  const context = { threadId, title, isGroup };
  const byId = new Map();
  for (const raw of page.messages) {
    const item = message(raw, context);
    if (!item) return fail("Check the WhatsApp message format.");
    if (!byId.has(item.messageId)) byId.set(item.messageId, item);
  }
  // The page lists messages oldest first.
  const all = Array.from(byId.values());
  const before = cursor ? cursor.slice(7) : null;
  const end = before === null ? all.length : all.findIndex(item => item.messageId === before);
  if (before !== null && end < 0) return fail("WhatsApp did not load the message at this cursor. Read again without a cursor.");
  const older = all.slice(0, end);
  if (before !== null && !older.length) return fail("WhatsApp loaded no messages older than this cursor.");
  const kept = older.slice(-limit);
  const more = older.length > kept.length;
  return {
    ok: true, inspectedCount: all.length,
    output: {
      availability: "available", source: "page", note: pageNote, threadId, url: origin + "/", title, isGroup,
      community: clip(row.community, 200) || null, archived, participants: [], count: kept.length,
      syncing: page.syncing === true, closed: page.restored === true,
      // A short window does not prove the start of the chat.
      hasMore: more ? true : null, nextCursor: more ? "before:" + kept[0].messageId : null, messages: kept
    }
  };
}
