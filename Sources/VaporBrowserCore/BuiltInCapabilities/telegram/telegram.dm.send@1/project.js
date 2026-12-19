const origin = "https://web.telegram.org";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const chatId = value => typeof value === "string" && /^-?\d{1,20}$/.test(value.trim()) ? value.trim() : "";

// Telegram user ids are positive. Basic groups are negative, and channels and supergroups start with -100.
function peerLabel(id) {
  if (!id.startsWith("-")) return "person";
  return /^-100\d{4,}$/.test(id) ? "group or channel" : "group";
}

function preflight(params, payload) {
  const dom = payload?.dom ?? {};
  if (typeof params.text !== "string" || !clean(params.text)) return fail("Message text must not be empty.");
  if (params.text.length > 4096) return fail("Telegram messages are limited to 4,096 characters.");
  const id = chatId(params.threadId);
  if (!id) return fail("Enter the threadId, a chat id such as 777000001, from telegram.dm.inbox.read@1.");
  if (dom.state === "needs_sign_in") return fail("Sign in to Telegram Web in this profile before sending.");
  if (dom.state === "locked") return fail("Unlock Telegram Web with its passcode before sending.");
  if (dom.state === "other_view") {
    return fail(dom.view === "archive" ? "Telegram shows the archived chats. Return to the chat list and retry."
      : dom.view === "search" ? "Telegram shows its search panel. Close it and retry."
      : dom.view === "folder" ? "Telegram shows a chat folder. Select All chats and retry."
      : "Telegram shows another panel. Return to the chat list and retry.");
  }
  if (dom.state === "dialog") return fail("Close the open Telegram dialog and retry.");
  if (dom.state !== "available") return fail("Wait for Telegram to load the chat list.");
  if (dom.pathname !== "/a/") return fail("Open Telegram Web at web.telegram.org/a/.");
  // Freeze the signed-in account. The send re-checks it before each step.
  const viewer = typeof dom.viewerId === "string" && /^\d{1,20}$/.test(dom.viewerId) ? dom.viewerId : "";
  if (!viewer || payload.viewerSubject !== "@" + viewer) return fail("Telegram shows a different account than the one this profile signed in with.");
  if (dom.matches === 0) {
    return fail("Telegram does not show chat " + id + " in the All chats list. Check the threadId with telegram.dm.inbox.read@1.");
  }
  if (dom.matches !== 1) return fail("Telegram shows chat " + id + " more than once. Check the chat list.");
  if (!dom.row || typeof dom.row !== "object") return fail("Check the Telegram chat list format.");
  const row = dom.row;
  const title = clean(row.title);
  if (!title || title !== row.title || title.length > 256) return fail("Telegram did not show one title for chat " + id + ".");
  if ((row.kind === "private") !== !id.startsWith("-") || (row.kind !== "private" && row.kind !== "group")) {
    return fail("The Telegram chat list shows chat " + id + " as another kind of chat. Check the threadId.");
  }
  if (row.forum === true) return fail("This Telegram chat is a forum with topics. Sending to a topic is not supported.");
  if (row.community === true) return fail("This Telegram chat is a community. Sending to it is not supported.");
  if (row.draft !== false) {
    return fail(row.draft === true ? "This Telegram chat holds an unsent draft. Send or clear it in Telegram first."
      : "Telegram did not report whether this chat holds a draft.");
  }
  return {
    ok: true,
    resolved: { viewerId: viewer, threadTitle: title },
    summaryDetail: "Telegram message to " + title + " (" + peerLabel(id) + " " + id + "). Opening the chat marks it read."
  };
}

function readback(params, dom) {
  const id = chatId(params.threadId);
  if (!id) return { status: "unknown", output: null, reason: "Enter the threadId from telegram.dm.inbox.read@1." };
  if (dom.hash !== "#" + id || dom.listKey !== id + "_-1_thread" || dom.headerPeer !== id) {
    return { status: "unknown", output: null, reason: "The Telegram tab left the chat before the message could be read back." };
  }
  if (typeof dom.viewerId !== "string" || !/^\d{1,20}$/.test(dom.viewerId) || dom.viewerId !== dom.confirmedViewerId) {
    return { status: "unknown", output: null, reason: "Telegram is signed in as someone other than the confirmed person, so the send could not be read back." };
  }
  // A chat where the person cannot post shows no message box, so the send typed nothing.
  if (dom.composerPresent === false && dom.matchCount === 0 && dom.listKey === id + "_-1_thread") {
    return { status: "absent", output: null, reason: "Telegram shows no message box in this chat, so nothing was typed or sent. You may not be allowed to post here." };
  }
  const count = Number.isSafeInteger(dom.matchCount) ? dom.matchCount : -1;
  if (count > 1) return { status: "unknown", output: null, reason: "Telegram shows more than one matching message. Check the chat." };
  if (count === 0) {
    if (dom.composerHoldsText === true) return { status: "absent", output: null, reason: "The message was not sent. Its text stays in the Telegram message box as a draft in this chat, which Telegram syncs to the person's other devices. Tell the person, who can send or delete it. Later sends to this chat refuse until the draft is gone." };
    return { status: "unknown", output: null, reason: dom.composerCleared === true
      ? "The message box cleared, but the sent message was not visible yet."
      : "Could not verify whether the Telegram message was sent." };
  }
  if (count !== 1 || dom.newestMatches !== true) {
    return { status: "unknown", output: null, reason: "The matching message is not the newest one you sent in this chat. Check the chat." };
  }
  if (dom.newestStatus === "pending") {
    return { status: "unknown", output: null, reason: "Telegram still shows the clock on the message. Check the chat before sending again." };
  }
  if (dom.newestStatus === "failed") {
    return { status: "unknown", output: null, reason: "Telegram marked the message as not sent. Check the chat before sending again." };
  }
  if (dom.newestStatus !== "succeeded" && dom.newestStatus !== "read") {
    return { status: "unknown", output: null, reason: "Telegram showed the message without a sent mark." };
  }
  if (dom.composerCleared !== true) {
    return { status: "unknown", output: null, reason: "The message appeared, but the message box did not clear after sending." };
  }
  const output = { sent: true, threadId: id, url: origin + "/a/#" + id, readByRecipient: dom.newestStatus === "read" };
  if (typeof dom.messageId === "string" && /^\d{1,12}$/.test(dom.messageId)) output.messageId = dom.messageId;
  if (typeof dom.chatClosed === "boolean") output.chatClosed = dom.chatClosed;
  return { status: "applied", output };
}

export function transform({ mode, params = {}, payload } = {}) {
  if (mode === "verify_preflight") {
    if (payload?.origin !== origin) return fail("Use Telegram Web to send this message.");
    return preflight(params, payload);
  }
  if (mode === "verify_readback") return readback(params, payload?.domReadback ?? payload?.dom ?? payload ?? {});
  return fail("unsupported_mode");
}
