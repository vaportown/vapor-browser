const origin = "https://www.reddit.com";
const failure = reason => ({ ok: false, reason });
const unknown = reason => ({ status: "unknown", output: null, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const roomPattern = /^!([A-Za-z0-9_-]{1,120}):reddit\.com$/;
const eventPattern = /^\$[A-Za-z0-9_+/=-]{1,120}$/;
const usernamePattern = /^[A-Za-z0-9_-]{1,64}$/;
const directTypes = { direct: "direct", reddit_titled_direct: "titled_direct" };
const duplicateWindowMs = 10 * 60 * 1000;

function matrixUser(id) {
  const match = typeof id === "string" ? id.match(/^@(t2_[a-z0-9]{1,32}):reddit\.com$/i) : null;
  return match ? match[1] : null;
}

function username(value) {
  return typeof value === "string" && usernamePattern.test(value) ? value : null;
}

function request(params) {
  // The chat textarea stores line breaks as \n.
  const text = typeof params.text === "string" ? params.text.replace(/\r\n?/g, "\n") : "";
  const threadId = clean(params.threadId);
  const recipient = clean(params.recipientUsername).replace(/^\/?u\//i, "");
  if (!text.trim() || text.length > 10000) return { error: "Enter message text up to 10,000 characters." };
  if (Boolean(threadId) === Boolean(recipient)) return { error: "Provide exactly one of threadId or recipientUsername." };
  if (threadId && !roomPattern.test(threadId)) {
    return { error: "Enter a Reddit chat threadId from reddit.dm.inbox.read@1, such as !abc123:reddit.com." };
  }
  if (recipient && !/^[A-Za-z0-9_-]{3,32}$/.test(recipient)) return { error: "Enter a Reddit username without u/." };
  return { text, threadId, recipient };
}

// Shared by preflight and readback: the page, the chat session, and the resolved room must name the same person and room.
function target(page, req) {
  if (page?.origin !== origin || page.signedOut !== false || !/^t2_[a-z0-9]{1,32}$/i.test(page.viewerId ?? "")) {
    return { error: "Open Reddit chat in the signed-in profile." };
  }
  const login = page.viewerLogin;
  if (login?.status !== 200 || "t2_" + login.id !== page.viewerId || !username(login.name)) {
    return { error: "Check the signed-in Reddit login and retry." };
  }
  const chat = page.chat;
  if (chat?.status === "no_session") return { error: "Open Reddit chat once in this profile to refresh its session, then retry." };
  if (chat?.viewer !== "@" + page.viewerId + ":reddit.com") {
    return { error: "Reddit chat is signed in as a different person than the page." };
  }
  const resolution = page.resolution || {};
  let recipientId = null;
  if (req.recipient) {
    const found = resolution.recipient;
    if (found?.status === 404 || (found?.status === 200 && !found.id)) return { error: "Reddit has no user u/" + req.recipient + "." };
    if (found?.status !== 200 || !/^[a-z0-9]{1,32}$/.test(found.id ?? "") ||
        clean(found.name).toLowerCase() !== req.recipient.toLowerCase()) {
      return { error: "Reddit did not confirm the user u/" + req.recipient + "." };
    }
    recipientId = "t2_" + found.id;
    if (recipientId === page.viewerId) return { error: "Choose a recipient other than the signed-in person." };
    if (!Array.isArray(resolution.candidates)) return { error: "Reddit chat did not return the conversation list." };
    if (resolution.candidates.length === 0) {
      return { error: "No Reddit chat with u/" + found.name + " exists yet. Start it on Reddit, then send with its threadId." };
    }
    if (resolution.candidates.length !== 1 || resolution.roomId !== resolution.candidates[0]) {
      return { error: "More than one Reddit chat matches u/" + found.name + ". Send with a threadId instead." };
    }
  } else if (resolution.roomId !== req.threadId) {
    return { error: "Reddit chat resolved a different conversation than requested." };
  }
  const roomId = resolution.roomId;
  if (!roomPattern.test(roomId ?? "") || chat.roomId !== roomId) return { error: "Reddit chat resolved a different conversation than requested." };
  if (chat.status === "http_403" || chat.status === "http_404") {
    return { error: "The signed-in person has not joined this Reddit chat." };
  }
  if (chat.status === "http_429") return { error: "Reddit chat is rate limiting this profile. Wait before retrying." };
  if (chat.status !== "ok" || !Array.isArray(chat.recent) || !Array.isArray(chat.participants) ||
      !chat.members || typeof chat.members !== "object") {
    return { error: "Reddit chat did not return this conversation." };
  }
  const kind = directTypes[chat.chatType];
  if (!kind) return { error: "This Reddit chat is not a direct conversation." };
  if (chat.members[chat.viewer]?.membership !== "join") return { error: "The signed-in person has not joined this Reddit chat." };
  const others = new Set();
  for (const id of chat.participants) {
    const user = matrixUser(id);
    if (!user) return { error: "A Reddit chat participant has an unrecognized ID." };
    others.add(user);
  }
  for (const [id, member] of Object.entries(chat.members)) {
    const user = matrixUser(id);
    if (user && member?.membership === "join") others.add(user);
  }
  if (kind === "direct" && !others.has(page.viewerId)) return { error: "This Reddit direct chat does not include the signed-in person." };
  others.delete(page.viewerId);
  if (others.size === 0) return { error: "This Reddit chat has no other member to receive the message." };
  if (recipientId && (others.size !== 1 || !others.has(recipientId))) {
    return { error: "The resolved Reddit chat includes people other than u/" + req.recipient + "." };
  }
  const names = Array.from(others).sort().map(id => username(chat.members["@" + id + ":reddit.com"]?.name));
  if (names.some(name => !name)) return { error: "Reddit chat did not name every member of this conversation." };
  return { roomId, roomLocal: roomPattern.exec(roomId)[1], kind, viewerName: login.name, names, chat };
}

function matchingSends(chat, viewerId, text) {
  return chat.recent.filter(e => matrixUser(e?.sender) === viewerId && !e.replaces && e.redacted !== true &&
    typeof e.body === "string" && e.body === text);
}

export function transform({ mode, params = {}, payload } = {}) {
  const req = request(params);
  if (req.error) return failure(req.error);
  if (mode === "verify_preflight") {
    const page = payload?.dom;
    if (payload?.origin !== origin || payload.viewerHandle !== "@" + page?.viewerId) {
      return failure("Check the signed-in Reddit profile and retry.");
    }
    const found = target(page, req);
    if (found.error) return failure(found.error);
    for (const event of found.chat.recent) {
      if (!eventPattern.test(event?.eventId ?? "") || !Number.isSafeInteger(event.ageMs)) {
        return failure("A Reddit chat message is missing its ID or time.");
      }
    }
    if (matchingSends(found.chat, page.viewerId, req.text).some(e => e.ageMs <= duplicateWindowMs)) {
      return failure("This Reddit chat already has the same message from you in the last 10 minutes.");
    }
    const who = found.names.map(name => "u/" + name).join(", ");
    return {
      ok: true,
      // Readback gets these as parameters. A threadId here would replace a recipient's lookup there.
      resolved: { roomLocal: found.roomLocal, resolvedThreadId: found.roomId, viewerId: page.viewerId, viewerName: found.viewerName },
      summaryDetail: "Chat message as u/" + found.viewerName + " to " + who + " in " + found.roomId
    };
  }
  if (mode === "verify_readback") {
    const page = payload?.domReadback;
    const found = target(page, req);
    if (found.error) return unknown(found.error);
    if (page.pageRoom !== found.roomId) return unknown("The tab left the Reddit chat before readback.");
    const fresh = matchingSends(found.chat, page.viewerId, req.text)
      .filter(e => eventPattern.test(e.eventId ?? "") && Number.isSafeInteger(e.ageMs) && e.ageMs >= -5000 && e.ageMs <= 120000 &&
        (e.roomId === null || e.roomId === found.roomId));
    if (fresh.length !== 1) {
      return unknown(fresh.length > 1
        ? "Reddit chat shows more than one matching message from you. Check the conversation."
        : "Reddit chat does not show the message yet. Check the conversation before retrying.");
    }
    return {
      status: "applied",
      output: {
        sent: true, threadId: found.roomId, messageId: fresh[0].eventId, sender: found.viewerName,
        recipients: found.names, deliveredAtMs: fresh[0].ts,
        url: origin + "/chat/room/" + found.roomId
      }
    };
  }
  return failure("Unsupported Reddit chat message operation.");
}
