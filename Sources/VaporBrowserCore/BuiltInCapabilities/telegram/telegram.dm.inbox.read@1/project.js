const origin = "https://web.telegram.org";
const fail = reason => ({ ok: false, reason });
// Code points keep emoji intact. Drop unpaired surrogates the page can carry.
const clip = (value, limit) => typeof value !== "string" ? "" : Array.from(value.replace(/\s+/g, " ").trim())
  .filter(ch => ch.length !== 1 || ch < "\ud800" || ch > "\udfff").slice(0, limit).join("");
const statuses = ["read", "succeeded", "pending", "failed", "unknown"];
const pageNote = "Read from the Telegram Web All chats list in a background tab. Message ids and exact times are not shown there: " +
  "timeLabel is the list's own label, such as 14:05, Mon or Dec 12. hasMore is null when the list may continue but did not load in time. " +
  "Cursors hold a position and the chat before it, so a reordered list asks for a fresh read. The read opens no chat and marks nothing read. " +
  "It stops when the tab is in front of the person.";
const cap = 400;

// Shared page states. A tab in front of the person or another view of the list is left alone.
function pageState(page) {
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
  if (page.focused !== false || page.view !== "chats") return fail("Check the Telegram chat list format.");
  return null;
}

// Telegram user ids are positive. Basic groups are negative, and channels and supergroups start with -100.
function peerType(id) {
  if (!id.startsWith("-")) return "user";
  return /^-100\d{4,}$/.test(id) ? "channel" : "chat";
}

function badgeOf(badge) {
  if (badge === null || badge === undefined) return { unread: false, unreadCount: 0, mentioned: false, pinned: false };
  if (typeof badge !== "object" || typeof badge.text !== "string" || !Array.isArray(badge.icons) ||
      !badge.icons.every(icon => typeof icon === "string")) return null;
  const text = clip(badge.text, 16);
  const mentioned = badge.icons.includes("icon-mention");
  const counted = /^\d[\d.,]*\s?[KkMm]?$/.test(text);
  if (text && !counted) return null;
  // An empty badge without an icon is a chat the person marked unread.
  const marked = !text && badge.icons.length === 0;
  // Compact counters such as 1.2K, manual marks and mention-only badges show no exact count.
  const unreadCount = /^\d{1,7}$/.test(text) ? Number(text) : counted || marked || mentioned ? null : 0;
  return {
    unread: counted || marked || mentioned, unreadCount, mentioned,
    // The pin icon hides behind an unread counter, so an unread chat's pin state is unknown.
    pinned: badge.icons.includes("icon-pin-filled") ? true : (counted || marked || mentioned ? null : false)
  };
}

function project(row) {
  if (!row || typeof row !== "object") return null;
  const match = typeof row.href === "string" ? row.href.match(/^#(-?\d{1,20})$/) : null;
  if (!match || (row.kind !== "private" && row.kind !== "group")) return null;
  const threadId = match[1];
  const type = peerType(threadId);
  if ((row.kind === "private") !== (type === "user")) return null;
  const title = clip(row.title, 200);
  if (!title || typeof row.muted !== "boolean" || typeof row.draft !== "boolean") return null;
  if (row.outgoing !== null && !statuses.includes(row.outgoing)) return null;
  for (const key of ["timeLabel", "sender", "summary"]) {
    if (row[key] !== null && row[key] !== undefined && typeof row[key] !== "string") return null;
  }
  const badge = badgeOf(row.badge);
  if (!badge) return null;
  const isFromViewer = row.outgoing !== null;
  const text = clip(row.summary, 600) || null;
  const shownSender = clip(row.sender, 100) || null;
  const lastMessage = text === null && !isFromViewer ? null : {
    messageId: null, threadId,
    // Private chats name no sender in the list. The other person is the chat itself.
    sender: isFromViewer ? null : shownSender ?? (type === "user" ? title : null),
    isFromViewer, text, deliveredAtMs: null,
    readByRecipient: row.outgoing === "read" ? true : isFromViewer && row.outgoing !== "unknown" ? false : null
  };
  return {
    threadId, url: origin + "/a/#" + threadId, title, peerType: type,
    isGroup: type === "user" ? false : type === "chat" ? true : null,
    isForum: row.forum === true, participants: [], lastMessage, timeLabel: clip(row.timeLabel, 40) || null,
    lastActivityMs: null, unread: badge.unread, unreadCount: badge.unreadCount, mentioned: badge.mentioned,
    muted: row.muted, pinned: badge.pinned, hasDraft: row.draft
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const limit = params.maxItems ?? 20;
  const unreadOnly = params.unreadOnly ?? false;
  const cursor = params.cursor ?? null;
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) return fail("Choose a maximum from 1 to 100 chats.");
  if (typeof unreadOnly !== "boolean") return fail("Set unreadOnly to true or false.");
  const position = typeof cursor === "string" ? cursor.match(/^o:(\d{1,3}):(-?\d{1,20})$/) : null;
  if (cursor !== null && (!position || Number(position[1]) < 1 || Number(position[1]) >= cap)) {
    return fail("Use a cursor returned by telegram.dm.inbox.read@1.");
  }
  if (mode !== "project_dom" || page?.origin !== origin || page.pathname !== "/a/") {
    return fail("Open the Telegram Web chat list at web.telegram.org/a/.");
  }
  const state = pageState(page);
  if (state) return state;
  if (page.viewerId !== null && page.viewerId !== undefined && !(typeof page.viewerId === "string" && /^\d{1,20}$/.test(page.viewerId))) {
    return fail("Check the Telegram chat list format.");
  }
  if (!Array.isArray(page.rows) || page.rows.length > 400 || typeof page.atEnd !== "boolean") {
    return fail("Check the Telegram chat list format.");
  }
  const seen = new Set();
  const found = [];
  for (const [index, row] of page.rows.entries()) {
    const item = project(row);
    if (!item) return fail("Check the Telegram chat list format.");
    if (seen.has(item.threadId)) continue;
    seen.add(item.threadId);
    found.push({ item, order: typeof row.top === "number" && Number.isFinite(row.top) ? row.top : null, index });
  }
  if (!found.length && !page.atEnd) return fail("Telegram did not load the chat list. Reload the page and try again.");
  // Rows are positioned absolutely in list order. Fall back to page order when a position is missing.
  if (found.every(entry => entry.order !== null)) found.sort((a, b) => a.order - b.order || a.index - b.index);
  const all = found.map(entry => entry.item);
  const filtered = unreadOnly ? all.filter(item => item.unread) : all;
  const offset = position ? Number(position[1]) : 0;
  // Chats move to the top as messages arrive. A different chat before the cursor means the list changed.
  if (position && filtered[offset - 1]?.threadId !== position[2]) {
    return fail("The Telegram chat list changed since the last page. Read again without a cursor.");
  }
  const items = filtered.slice(offset, Math.min(offset + limit, cap));
  const end = offset + items.length;
  const more = filtered.length > end;
  // The list loads more chats as it scrolls, slowly in a background tab. Only the end of the list proves there are no more,
  // so an unproven end keeps a cursor to try again. The read stops at the first 400 chats.
  const truncated = end >= cap;
  const hasMore = truncated ? null : more ? true : page.atEnd ? false : null;
  const next = !truncated && items.length && (more || !page.atEnd) ? "o:" + end + ":" + items[items.length - 1].threadId : null;
  return {
    ok: true, inspectedCount: all.length,
    output: {
      availability: "available", source: "page", note: pageNote, viewerId: page.viewerId ?? null, unreadOnly, count: items.length,
      hasMore, nextCursor: next, ...(truncated ? { truncated } : {}), items
    }
  };
}
