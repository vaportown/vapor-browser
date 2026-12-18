const origin = "https://www.reddit.com";
const failure = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const roomPattern = /^![A-Za-z0-9_-]{1,120}:reddit\.com$/;
const legacyPattern = /^t4_[a-z0-9]{1,16}$/;
const eventPattern = /^\$[A-Za-z0-9_+/=-]{1,120}$/;
const usernamePattern = /^[A-Za-z0-9_-]{1,64}$/;
const directTypes = { direct: "direct", reddit_titled_direct: "titled_direct" };

function matrixUser(id) {
  const match = typeof id === "string" ? id.match(/^@(t2_[a-z0-9]{1,32}):reddit\.com$/i) : null;
  return match ? match[1] : null;
}

function username(value) {
  return typeof value === "string" && usernamePattern.test(value) ? value : null;
}

// Reserve space for the envelope and metadata. Each non-ASCII code unit uses at most three UTF-8 bytes.
// Keep the newest messages when the page is too large; items arrive oldest first.
function bounded(oldestFirst) {
  const items = oldestFirst.slice().reverse();
  let room = 224 * 1024;
  for (const [count, item] of items.entries()) {
    const json = JSON.stringify(item);
    room -= json.length + 1;
    if (room >= 0) {
      for (const run of json.match(/[^\x00-\x7f]+/g) || []) room -= 2 * run.length;
    }
    if (room < 0) return { count, messages: items.slice(0, count).reverse(), truncated: true };
  }
  return { count: oldestFirst.length, messages: oldestFirst };
}

function chatThread(page, threadId, viewerId, limit) {
  const chat = page.chat;
  if (chat?.status === "no_session") return failure("Open Reddit chat once in this profile to refresh its session, then retry.");
  if (chat?.status === "http_429") return failure("Reddit chat is rate limiting this profile. Wait before retrying.");
  if (chat?.status === "http_403" || chat?.status === "http_404") {
    return failure("The signed-in Reddit account has not joined this chat. Accept a chat request on Reddit before reading it.");
  }
  if (chat?.status !== "ok" || !Array.isArray(chat.events) || !chat.members || typeof chat.members !== "object" ||
      !Array.isArray(chat.participants)) {
    return failure("Reddit chat did not return this conversation.");
  }
  if (chat.viewer !== "@" + viewerId + ":reddit.com") {
    return failure("Reddit chat is signed in as a different account than the page.");
  }
  if (typeof chat.chatType !== "string") return failure("The Reddit chat conversation is missing its type.");
  const kind = directTypes[chat.chatType];
  if (!kind) return failure("This Reddit chat is not a direct conversation.");
  if (chat.viewer && chat.members[chat.viewer]?.membership !== "join") {
    return failure("The signed-in Reddit account has not joined this chat.");
  }
  if (chat.chatType === "direct" && chat.participants.length > 0 &&
      !chat.participants.some(id => matrixUser(id) === viewerId)) {
    return failure("This Reddit direct chat does not include the signed-in account.");
  }
  const nameOf = user => username(chat.members["@" + user + ":reddit.com"]?.name);
  const ids = new Set();
  for (const id of chat.participants) {
    const user = matrixUser(id);
    if (!user) return failure("A Reddit chat participant has an unrecognized ID.");
    ids.add(user);
  }
  for (const [id, member] of Object.entries(chat.members)) {
    const user = matrixUser(id);
    if (user && member?.membership === "join") ids.add(user);
  }
  ids.delete(viewerId);

  // Matrix returns newest first. Apply edits to their originals and list oldest first.
  const byId = new Map();
  const edits = [];
  for (const event of chat.events) {
    const sender = matrixUser(event?.sender);
    if (event?.type !== "m.room.message" || !eventPattern.test(event.eventId ?? "") || !sender ||
        !Number.isSafeInteger(event.ts)) {
      return failure("A Reddit chat message is missing its ID, sender, or time.");
    }
    if (event.roomId !== null && event.roomId !== threadId) {
      return failure("Reddit chat returned a message from another conversation.");
    }
    if (event.replaces) {
      edits.push(event);
      continue;
    }
    if (byId.has(event.eventId)) continue;
    byId.set(event.eventId, {
      messageId: event.eventId, threadId, sender: nameOf(sender), senderId: sender,
      text: event.redacted ? "" : String(event.body ?? ""), deliveredAtMs: event.ts,
      isFromViewer: sender === viewerId, edited: false, deleted: event.redacted === true,
      type: typeof event.msgtype === "string" ? event.msgtype : null
    });
  }
  for (const edit of edits.sort((a, b) => a.ts - b.ts)) {
    const original = byId.get(edit.replaces);
    if (original && original.senderId === matrixUser(edit.sender)) {
      original.text = String(edit.body ?? "").replace(/^\* /, "");
      original.edited = true;
    }
  }
  const messages = Array.from(byId.values()).sort((a, b) => a.deliveredAtMs - b.deliveredAtMs);
  const end = typeof chat.end === "string" && /^[A-Za-z0-9_.~-]{1,256}$/.test(chat.end) ? chat.end : null;
  const hasMore = Boolean(end) && chat.events.length >= limit;
  return {
    inspectedCount: chat.events.length,
    output: {
      threadId, source: "chat", kind, url: origin + "/chat/room/" + threadId,
      participants: Array.from(ids).sort().map(userId => ({ username: nameOf(userId), userId })),
      ...bounded(messages), hasMore, nextCursor: hasMore ? end : null
    }
  };
}

function legacyThread(page, threadId, viewerName, limit) {
  const legacy = page.messages;
  if (legacy?.status !== 200 || legacy.listing !== true || !Array.isArray(legacy.threads)) {
    return failure("Reddit did not return archived private messages.");
  }
  const flatten = (message, out, depth) => {
    out.push(message);
    if (depth < 4) for (const reply of message.replies || []) flatten(reply, out, depth + 1);
    return out;
  };
  const roots = legacy.threads.filter(root => (root?.first || root?.name) === threadId);
  if (roots.length !== 1) return failure("The archived Reddit conversation is not among the latest 100 threads.");
  const root = roots[0];
  const messages = [];
  for (const message of flatten(root, [], 0)) {
    if (message?.kind !== "t4" || !legacyPattern.test(message.name ?? "") || typeof message.created !== "number" ||
        (message !== root && message.first !== null && message.first !== threadId)) {
      return failure("An archived Reddit message is missing its ID, time, or thread.");
    }
    messages.push({
      messageId: message.name, threadId, sender: username(message.author), senderId: null,
      text: String(message.body ?? ""), deliveredAtMs: Math.round(message.created * 1000),
      isFromViewer: clean(message.author).toLowerCase() === viewerName.toLowerCase(),
      edited: false, deleted: false, type: null
    });
  }
  messages.sort((a, b) => a.deliveredAtMs - b.deliveredAtMs);
  const names = new Set();
  for (const message of flatten(root, [], 0)) {
    for (const name of [message.author, message.dest]) {
      const user = username(name);
      if (user && user.toLowerCase() !== viewerName.toLowerCase()) names.add(user);
    }
  }
  const kept = messages.slice(-limit);
  return {
    inspectedCount: messages.length,
    output: {
      threadId, source: "messages", kind: "archived_message", url: origin + "/message/messages/" + threadId.slice(3),
      title: clean(root.subject) || null,
      participants: Array.from(names).sort().map(name => ({ username: name, userId: null })),
      ...bounded(kept), hasMore: kept.length < messages.length, nextCursor: null
    }
  };
}

export function transform({ mode, params = {}, payload: page } = {}) {
  const threadId = clean(params.threadId);
  const limit = Math.min(100, Math.max(1, Math.floor(Number(params.maxItems ?? 25)) || 25));
  const cursor = params.cursor === undefined || params.cursor === null ? "" : String(params.cursor);
  const isChat = roomPattern.test(threadId);
  if (!isChat && !legacyPattern.test(threadId)) {
    return failure("Enter a threadId from reddit.dm.inbox.read@1, such as !abc123:reddit.com or t4_abc123.");
  }
  if (cursor && (!isChat || !/^[A-Za-z0-9_.~-]{1,256}$/.test(cursor))) {
    return failure("Use a cursor returned by reddit.dm.thread.read@1 for a chat conversation.");
  }
  if (mode !== "project_dom" || page?.origin !== origin || page.signedOut !== false ||
      !/^t2_[a-z0-9]{1,32}$/i.test(page.viewerId ?? "") || page.threadId !== threadId) {
    return failure("Open Reddit chat in the signed-in profile.");
  }
  const account = page.viewerAccount;
  if (account?.status !== 200 || "t2_" + account.id !== page.viewerId || !username(account.name)) {
    return failure("Check the signed-in Reddit account and retry.");
  }
  const result = isChat ? chatThread(page, threadId, page.viewerId, limit) : legacyThread(page, threadId, account.name, limit);
  if (result.ok === false) return result;
  return { ok: true, inspectedCount: result.inspectedCount, output: { viewer: account.name, ...result.output } };
}
