const origin = "https://web.whatsapp.com";
const fail = reason => ({ ok: false, reason });
const clean = value => typeof value === "string" ? value.replace(/[\u202a-\u202e\u2066-\u2069]/g, "").replace(/\s+/g, " ").trim() : "";
const isStrings = (value, max) => Array.isArray(value) && value.length <= max && value.every(item => typeof item === "string");

// The chat title is the threadId. Use it as whatsapp.dm.inbox.read@1 returned it.
function title(params) {
  const raw = typeof params.threadId === "string" ? params.threadId : "";
  const value = clean(raw);
  return value && value === raw && value.length <= 200 ? value : "";
}

// Status marks sit in the time line of the person's own messages. Check failure and pending before read.
function statusOf(marks) {
  for (const name of marks) {
    if (/fail|error|alert/i.test(name)) return "failed";
    if (/clock|pending|(^|[-_])time$/i.test(name)) return "pending";
    if (/(^|[-_])read$|dblcheck-ack/i.test(name)) return "read";
    if (/dblcheck|delivered|double/i.test(name)) return "delivered";
    if (/(^|[-_])(check|sent)$/i.test(name)) return "sent";
  }
  return null;
}

function preflight(params, payload) {
  const dom = payload?.dom ?? {};
  if (typeof params.text !== "string" || !clean(params.text)) return fail("Message text must not be empty.");
  if (params.text.length > 4096) return fail("This operation sends WhatsApp messages of up to 4,096 characters.");
  const chat = title(params);
  if (!chat) return fail("Enter the threadId, the chat title, exactly as whatsapp.dm.inbox.read@1 returned it.");
  if (dom.state === "needs_sign_in") return fail("Link WhatsApp Web in this profile with the QR code before sending.");
  if (dom.state === "locked") return fail("Unlock WhatsApp Web before sending.");
  if (dom.state === "other_session") return fail("Another WhatsApp Web window holds the session. Choose Use here in WhatsApp yourself, then retry.");
  if (dom.state === "other_view") {
    return fail(dom.view === "archive" ? "WhatsApp shows the archived chats. Return to the chat list and retry."
      : dom.view === "search" ? "WhatsApp shows a search. Clear it and retry."
      : dom.view === "filter" ? "WhatsApp shows a filtered list. Select All and retry."
      : "WhatsApp shows another panel. Return to the chat list and retry.");
  }
  if (dom.state === "dialog") return fail("Close the open WhatsApp dialog and retry.");
  if (dom.state !== "available") {
    return fail(dom.syncing === true ? "WhatsApp Web is still loading in this tab. Run whatsapp.dm.inbox.read@1 in this profile, then prepare again."
      : "Wait for WhatsApp to load the chat list.");
  }
  if (dom.pathname !== "/") return fail("Open WhatsApp Web at web.whatsapp.com.");
  // Freeze the linked account. The send re-checks it before each step.
  const viewer = typeof dom.viewerId === "string" && /^\d{5,20}$/.test(dom.viewerId) ? dom.viewerId : "";
  if (!viewer || payload.viewerSubject !== "@" + viewer) return fail("WhatsApp shows a different account than the one this profile linked.");
  if (dom.matches === 0) {
    return fail("WhatsApp does not show a chat titled " + chat + " among the chats it draws at the top of the list. Check the title with whatsapp.dm.inbox.read@1.");
  }
  if (dom.matches !== 1) return fail("WhatsApp shows more than one chat titled " + chat + ". Send from WhatsApp so the right chat is chosen.");
  const row = dom.row;
  if (!row || typeof row !== "object" || row.title !== chat || typeof row.rowIndex !== "string" || !/^\d{1,5}$/.test(row.rowIndex)) {
    return fail("Check the WhatsApp chat list format.");
  }
  if (row.draft !== false) {
    return fail(row.draft === true ? "This WhatsApp chat holds an unsent draft. Send or clear it in WhatsApp first."
      : "WhatsApp did not report whether this chat holds a draft.");
  }
  const community = clean(row.community);
  return {
    ok: true,
    resolved: { viewerId: viewer, rowIndex: row.rowIndex },
    summaryDetail: "WhatsApp message to " + chat + (community ? " in " + community : "") + ". Opening the chat marks it read."
  };
}

function readback(params, dom) {
  const chat = title(params);
  if (!chat) return { status: "unknown", output: null, reason: "Enter the threadId from whatsapp.dm.inbox.read@1." };
  if (dom.openTitle !== chat) {
    return { status: "unknown", output: null, reason: "The WhatsApp tab left the chat before the message could be read back." };
  }
  if (typeof dom.viewerId !== "string" || !/^\d{5,20}$/.test(dom.viewerId) || dom.viewerId !== dom.confirmedViewerId) {
    return { status: "unknown", output: null, reason: "WhatsApp is signed in as someone other than the confirmed person, so the send could not be read back." };
  }
  const closed = typeof dom.chatClosed === "boolean" ? { chatClosed: dom.chatClosed } : {};
  const count = Number.isSafeInteger(dom.matchCount) ? dom.matchCount : -1;
  // A chat where the person cannot post, such as an admins-only group, shows no message box, so the send typed nothing.
  if (dom.composerPresent === false && count === 0) {
    return { status: "absent", output: null, reason: "WhatsApp shows no message box in this chat, so nothing was typed or sent. Only admins may be able to post here." };
  }
  if (count > 1) return { status: "unknown", output: null, reason: "WhatsApp shows more than one matching message. Check the chat." };
  if (count === 0) {
    if (dom.composerHoldsText === true) return { status: "absent", output: null, reason: "The message was not sent. Its text stays in the WhatsApp message box as a draft in this chat. Tell the person, who can send or delete it. Later sends to this chat refuse until the draft is gone." };
    return { status: "unknown", output: null, reason: dom.composerCleared === true
      ? "The message box cleared, but the sent message was not visible yet."
      : "Could not verify whether the WhatsApp message was sent." };
  }
  if (count !== 1 || dom.newestMatches !== true || !isStrings(dom.newestMarks, 12)) {
    return { status: "unknown", output: null, reason: "The matching message is not the newest one you sent in this chat. Check the chat." };
  }
  const status = statusOf(dom.newestMarks);
  if (status === "pending") {
    return { status: "unknown", output: null, reason: "WhatsApp still shows the clock on the message. Check the chat before sending again." };
  }
  if (status === null) return { status: "unknown", output: null, reason: "WhatsApp showed the message without a sent mark." };
  if (status === "failed") {
    return { status: "unknown", output: null, reason: "WhatsApp marked the message as not sent. Check the chat before sending again." };
  }
  if (dom.composerCleared !== true) {
    return { status: "unknown", output: null, reason: "The message appeared, but the message box did not clear after sending." };
  }
  const output = { sent: true, threadId: chat, status, ...closed };
  if (typeof dom.messageId === "string" && /^[A-Za-z0-9@._:-]{4,200}$/.test(dom.messageId)) output.messageId = dom.messageId;
  return { status: "applied", output };
}

export function transform({ mode, params = {}, payload } = {}) {
  if (mode === "verify_preflight") {
    if (payload?.origin !== origin) return fail("Use WhatsApp Web to send this message.");
    return preflight(params, payload);
  }
  if (mode === "verify_readback") return readback(params, payload?.domReadback ?? payload?.dom ?? payload ?? {});
  return fail("unsupported_mode");
}
