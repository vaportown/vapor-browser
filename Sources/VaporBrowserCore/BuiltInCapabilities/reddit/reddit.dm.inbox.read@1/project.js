const origin = "https://www.reddit.com";
const failure = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const roomPattern = /^![A-Za-z0-9_-]{1,120}:reddit\.com$/;
const eventPattern = /^\$[A-Za-z0-9_+/=-]{1,120}$/;
const usernamePattern = /^[A-Za-z0-9_-]{1,64}$/;
// Reddit chat room types that carry person-to-person messages. Moderator mail and
// community channels use other types and stay out of this inbox.
const directTypes = { direct: "direct", reddit_titled_direct: "titled_direct" };

function matrixUser(id) {
  const match = typeof id === "string" ? id.match(/^@(t2_[a-z0-9]{1,32}):reddit\.com$/i) : null;
  return match ? match[1] : null;
}

function username(value) {
  return typeof value === "string" && usernamePattern.test(value) ? value : null;
}

// Reserve space for the envelope and metadata. Each non-ASCII code unit uses at most three UTF-8 bytes.
function bounded(items) {
  let room = 224 * 1024;
  for (const [count, item] of items.entries()) {
    const json = JSON.stringify(item);
    room -= json.length + 1;
    if (room >= 0) {
      for (const run of json.match(/[^\x00-\x7f]+/g) || []) room -= 2 * run.length;
    }
    if (room < 0) return { count, items: items.slice(0, count), truncated: true };
  }
  return { count: items.length, items };
}

function chatConversations(chat, viewerId, tab) {
  const rows = [...(tab === "requests" ? [] : chat.rooms), ...(tab === "inbox" ? [] : chat.invites)];
  const items = [];
  let skipped = 0;
  for (const room of rows) {
    if (!roomPattern.test(room?.roomId ?? "") || !["join", "invite"].includes(room.membership) ||
        !room.members || typeof room.members !== "object" || !Array.isArray(room.participants)) {
      return { error: "A Reddit chat conversation is missing its ID or members." };
    }
    if (typeof room.chatType !== "string") return { error: "A Reddit chat conversation is missing its type." };
    const kind = directTypes[room.chatType];
    if (!kind) {
      skipped++;
      continue;
    }
    const ids = new Set();
    for (const id of room.participants) {
      const user = matrixUser(id);
      if (!user) return { error: "A Reddit chat participant has an unrecognized ID." };
      ids.add(user);
    }
    for (const id of Array.isArray(room.heroes) ? room.heroes : []) {
      const user = matrixUser(id);
      if (user) ids.add(user);
    }
    for (const [id, member] of Object.entries(room.members)) {
      const user = matrixUser(id);
      if (user && ["join", "invite"].includes(member?.membership)) ids.add(user);
    }
    // A direct room lists both people. A list without the signed-in viewer belongs to another account.
    if (room.chatType === "direct" && room.participants.length > 0 &&
        !room.participants.some(id => matrixUser(id) === viewerId)) {
      return { error: "A Reddit direct chat does not include the signed-in account." };
    }
    ids.delete(viewerId);
    const nameOf = user => username(room.members["@" + user + ":reddit.com"]?.name);
    const participants = Array.from(ids).sort().map(userId => ({ username: nameOf(userId), userId }));
    let lastMessage = null;
    if (room.last) {
      const sender = matrixUser(room.last.sender);
      if (!eventPattern.test(room.last.eventId ?? "") || !sender || !Number.isSafeInteger(room.last.ts) ||
          (room.last.roomId !== null && room.last.roomId !== room.roomId)) {
        return { error: "A Reddit chat message is missing its ID, sender, or time." };
      }
      lastMessage = {
        messageId: room.last.eventId, sender: nameOf(sender), senderId: sender,
        text: room.last.redacted ? "" : String(room.last.body ?? ""), deliveredAtMs: room.last.ts
      };
    }
    const isRequest = room.membership === "invite";
    if (!isRequest && room.unreadCount !== null && !Number.isSafeInteger(room.unreadCount)) {
      return { error: "A Reddit chat conversation has an unreadable unread count." };
    }
    items.push({
      threadId: room.roomId, source: "chat", kind, isRequest,
      url: origin + "/chat/room/" + room.roomId,
      title: clean(room.name) || null, participants, lastMessage,
      unread: isRequest || (room.unreadCount ?? 0) > 0,
      lastActivityMs: lastMessage ? lastMessage.deliveredAtMs : null
    });
  }
  return { items, skipped };
}

function legacyConversations(threads, viewerName) {
  const items = [];
  const flatten = (message, out, depth) => {
    out.push(message);
    if (depth < 4) for (const reply of message.replies || []) flatten(reply, out, depth + 1);
    return out;
  };
  for (const root of threads) {
    if (root?.kind !== "t4" || !/^t4_[a-z0-9]{1,16}$/.test(root.name ?? "")) {
      return { error: "An archived Reddit message is missing its ID." };
    }
    const threadId = root.first || root.name;
    const messages = flatten(root, [], 0);
    for (const message of messages) {
      if (message?.kind !== "t4" || !/^t4_[a-z0-9]{1,16}$/.test(message.name ?? "") ||
          typeof message.created !== "number" || typeof message.isNew !== "boolean" ||
          (message !== root && message.first !== null && message.first !== threadId)) {
        return { error: "An archived Reddit message is missing its ID, time, or thread." };
      }
    }
    messages.sort((a, b) => a.created - b.created);
    const last = messages[messages.length - 1];
    const names = new Set();
    for (const message of messages) {
      for (const name of [message.author, message.dest]) {
        const user = username(name);
        if (user && user.toLowerCase() !== viewerName.toLowerCase()) names.add(user);
      }
    }
    items.push({
      threadId, source: "messages", kind: "archived_message", isRequest: false,
      url: origin + "/message/messages/" + threadId.slice(3),
      title: clean(root.subject) || null,
      participants: Array.from(names).sort().map(name => ({ username: name, userId: null })),
      lastMessage: {
        messageId: last.name, sender: username(last.author), senderId: null,
        text: String(last.body ?? ""), deliveredAtMs: Math.round(last.created * 1000)
      },
      unread: messages.some(m => m.isNew && clean(m.author).toLowerCase() !== viewerName.toLowerCase()),
      lastActivityMs: Math.round(last.created * 1000)
    });
  }
  return { items };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const source = String(params.source ?? "auto").toLowerCase();
  const tab = String(params.tab ?? "inbox").toLowerCase();
  const unreadOnly = params.unreadOnly === true;
  const maxItems = Math.min(100, Math.max(1, Math.floor(Number(params.maxItems ?? 20)) || 20));
  const cursor = params.cursor === undefined || params.cursor === null ? "" : String(params.cursor);
  if (!["auto", "chat", "messages"].includes(source)) return failure("source must be auto, chat, or messages.");
  if (!["inbox", "requests", "all"].includes(tab)) return failure("tab must be inbox, requests, or all.");
  if (source === "messages" && tab === "requests") return failure("Archived private messages have no requests. Use source chat.");
  if (cursor && !/^o:[0-9]{1,4}$/.test(cursor)) return failure("Use a cursor returned by reddit.dm.inbox.read@1.");
  if (mode !== "project_dom" || page?.origin !== origin || page.signedOut !== false ||
      !/^t2_[a-z0-9]{1,32}$/i.test(page.viewerId ?? "")) {
    return failure("Open Reddit chat in the signed-in profile.");
  }
  const account = page.viewerAccount;
  if (account?.status !== 200 || "t2_" + account.id !== page.viewerId || !username(account.name)) {
    return failure("Check the signed-in Reddit account and retry.");
  }
  const viewerName = account.name;
  let items = [];
  let skippedRooms = 0;
  let archive = null;

  if (source !== "messages") {
    const chat = page.chat;
    if (chat?.status === "no_session") return failure("Open Reddit chat once in this profile to refresh its session, then retry.");
    if (chat?.status === "http_429") return failure("Reddit chat is rate limiting this profile. Wait before retrying.");
    if (chat?.status !== "ok" || !Array.isArray(chat.rooms) || !Array.isArray(chat.invites)) {
      return failure("Reddit chat did not return the conversation list.");
    }
    if (chat.viewer !== "@" + page.viewerId + ":reddit.com") {
      return failure("Reddit chat is signed in as a different account than the page.");
    }
    const result = chatConversations(chat, page.viewerId, tab);
    if (result.error) return failure(result.error);
    items = items.concat(result.items);
    skippedRooms = result.skipped;
  }

  if (source !== "chat" && tab !== "requests") {
    const legacy = page.messages;
    const usable = legacy?.status === 200 && legacy.listing === true && Array.isArray(legacy.threads);
    if (!usable && source === "messages") return failure("Reddit did not return archived private messages.");
    if (usable) {
      const result = legacyConversations(legacy.threads, viewerName);
      if (result.error) return failure(result.error);
      items = items.concat(result.items);
      // Reddit returns the newest 100 archived threads; `after` means older ones were not read.
      archive = legacy.after === true ? "truncated" : "ok";
    } else {
      archive = "unavailable";
    }
  }

  const inspectedCount = items.length;
  const unreadCount = items.filter(item => item.unread).length;
  if (unreadOnly) items = items.filter(item => item.unread);
  items.sort((a, b) => (b.lastActivityMs ?? -1) - (a.lastActivityMs ?? -1) || (a.threadId < b.threadId ? -1 : 1));
  const offset = cursor ? Number(cursor.slice(2)) : 0;
  const page_ = items.slice(offset, offset + maxItems);
  const hasMore = offset + page_.length < items.length;
  const output = {
    source, tab, unreadOnly, viewer: viewerName, unreadCount, skippedRooms,
    ...(archive ? { archive } : {}),
    ...bounded(page_),
    hasMore, nextCursor: hasMore ? "o:" + (offset + page_.length) : null
  };
  if (output.truncated) {
    output.hasMore = true;
    output.nextCursor = "o:" + (offset + output.count);
  }
  return { ok: true, inspectedCount, output };
}
