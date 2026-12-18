function clampInt(value, fallback, minVal, maxVal) {
  if (typeof value === "number" && Number.isFinite(value)) {
    return Math.max(minVal, Math.min(maxVal, Math.trunc(value)));
  }
  if (typeof value === "string" && value.trim().length > 0) {
    const parsed = Number(value.trim());
    if (Number.isFinite(parsed)) {
      return Math.max(minVal, Math.min(maxVal, Math.trunc(parsed)));
    }
  }
  return fallback;
}

function parseBool(value) {
  if (value === true || value === false) return value;
  if (typeof value === "string") {
    const s = value.trim().toLowerCase();
    if (s === "true") return true;
    if (s === "false" || s === "") return false;
  }
  if (value === undefined || value === null) return false;
  return null;
}

function isCanonicalBskyHandle(raw) {
  if (typeof raw !== "string" || raw.length === 0 || raw.length > 253) return false;
  return /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/.test(raw);
}

function isDid(raw) {
  return typeof raw === "string" && /^did:[a-z0-9]+:[A-Za-z0-9._:%-]{4,128}$/.test(raw);
}

function isConvoId(raw) {
  return typeof raw === "string" && /^[A-Za-z0-9_-]{3,64}$/.test(raw) && !/^(?:inbox|settings|new)$/i.test(raw);
}

// The projector sandbox has no Date object, so convert RFC 3339 timestamps arithmetically.
function parseIsoMs(raw) {
  if (typeof raw !== "string") return null;
  const m = raw.trim().match(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:\d{2})$/i);
  if (!m) return null;
  const y = Number(m[1]);
  const mo = Number(m[2]);
  const d = Number(m[3]);
  const h = Number(m[4]);
  const mi = Number(m[5]);
  const s = Number(m[6]);
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 60) return null;
  const yy = mo <= 2 ? y - 1 : y;
  const era = Math.floor(yy / 400);
  const yoe = yy - era * 400;
  const mp = (mo + 9) % 12;
  const doy = Math.floor((153 * mp + 2) / 5) + d - 1;
  const doe = yoe * 365 + Math.floor(yoe / 4) - Math.floor(yoe / 100) + doy;
  const days = era * 146097 + doe - 719468;
  const frac = m[7] ? Number((m[7] + "00").slice(0, 3)) : 0;
  let offsetMin = 0;
  if (m[8].toUpperCase() !== "Z") {
    const sign = m[8][0] === "-" ? -1 : 1;
    offsetMin = sign * (Number(m[8].slice(1, 3)) * 60 + Number(m[8].slice(4, 6)));
  }
  const ms = ((days * 24 + h) * 60 + mi) * 60000 + s * 1000 + frac - offsetMin * 60000;
  return ms > 0 ? ms : null;
}

function decodePathname(rawPath) {
  const s = String(rawPath || "");
  return s.split("/").map((seg) => {
    try { return decodeURIComponent(seg); } catch (_) { return seg; }
  }).join("/");
}

function mapMember(m, viewerDid) {
  const did = m && typeof m.did === "string" ? m.did : "";
  const handle = m && typeof m.handle === "string" ? m.handle.toLowerCase() : "";
  const displayName = m && typeof m.displayName === "string" && m.displayName.trim() ? m.displayName.trim() : "";
  return { handle, did, displayName, isViewer: Boolean(viewerDid && did === viewerDid) };
}

function senderFor(did, membersByDid) {
  if (!did) return null;
  const m = membersByDid[did];
  return { handle: m ? m.handle : "", did, displayName: m ? m.displayName : "" };
}

function mapMessage(msg, threadId, membersByDid, viewerDid) {
  if (!msg || typeof msg !== "object" || typeof msg.id !== "string" || !msg.id) return null;
  const type = typeof msg.type === "string" ? msg.type : "";
  const deleted = type === "chat.bsky.convo.defs#deletedMessageView";
  if (!deleted && type && type !== "chat.bsky.convo.defs#messageView") return null;
  const senderDid = typeof msg.senderDid === "string" ? msg.senderDid : "";
  return {
    messageId: msg.id,
    threadId,
    sender: senderFor(senderDid, membersByDid),
    text: deleted ? "" : (typeof msg.text === "string" ? msg.text : ""),
    deliveredAtMs: parseIsoMs(msg.sentAt),
    isFromViewer: Boolean(viewerDid && senderDid === viewerDid),
    deleted,
    hasEmbed: msg.hasEmbed === true
  };
}

function viewerConflict(payload) {
  const session = payload && payload.session;
  const navHandle = typeof payload.viewerHandle === "string" ? payload.viewerHandle.trim().toLowerCase() : "";
  const sessionHandle = session && typeof session.handle === "string" ? session.handle.toLowerCase() : "";
  if (navHandle && sessionHandle && navHandle !== sessionHandle && navHandle !== (session.did || "")) {
    return "Bluesky chat session account @" + sessionHandle + " does not match the signed-in profile @" + navHandle + ".";
  }
  return "";
}

const CAP = "bluesky.dm.thread.read@1";

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope for " + CAP + "." };
  }
  if (envelope.mode !== "project_dom") {
    return { ok: false, reason: "Unsupported transform mode for " + CAP + "." };
  }
  const params = envelope.params || {};
  const convoId = typeof params.convoId === "string" ? params.convoId.trim() : "";
  if (!isConvoId(convoId)) {
    return { ok: false, reason: "Parameter convoId must be a Bluesky chat conversation id from bluesky.dm.inbox.read@1." };
  }
  const maxItems = clampInt(params.maxItems, 30, 1, 100);
  const payload = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
  if (payload.signedOut === true) {
    return { ok: false, reason: "Bluesky session appears signed out." };
  }
  const conflict = viewerConflict(payload);
  if (conflict) return { ok: false, reason: conflict };
  if (typeof payload.requestedConvoId === "string" && payload.requestedConvoId !== convoId) {
    return { ok: false, reason: "Bluesky chat read targeted conversation " + payload.requestedConvoId + " instead of " + convoId + "." };
  }
  const viewerDid = payload.session && isDid(payload.session.did) ? payload.session.did : null;
  const api = payload.api && typeof payload.api === "object" ? payload.api : null;
  if (!viewerDid || !api) {
    return { ok: false, reason: "Bluesky chat session is unavailable in this tab; the conversation could not be read." };
  }
  if (api.convoStatus === 400 && /^(?:InvalidConvo|ConvoNotFound|NotFound|InvalidRequest)$/.test(String(api.convoError || ""))) {
    return { ok: false, reason: "Bluesky conversation " + convoId + " was not found for this account." };
  }
  if (api.convoStatus !== 200 || !api.convo) {
    return { ok: false, reason: "Missing Bluesky chat getConvo response for conversation " + convoId + "." };
  }
  const convo = api.convo;
  if (convo.id !== convoId) {
    return { ok: false, reason: "Bluesky getConvo returned conversation " + String(convo.id) + " instead of " + convoId + "." };
  }
  if (!Array.isArray(convo.members)) {
    return { ok: false, reason: "Bluesky getConvo returned a conversation without members (schema drift)." };
  }
  const members = convo.members.map((m) => mapMember(m, viewerDid));
  if (!members.some((m) => m.isViewer)) {
    return { ok: false, reason: "Bluesky conversation " + convoId + " does not list the signed-in account as a member." };
  }
  if (api.messagesStatus !== 200 || api.hasMessagesArray !== true || !Array.isArray(api.messages)) {
    return { ok: false, reason: "Missing Bluesky chat getMessages response for conversation " + convoId + "." };
  }
  const membersByDid = {};
  for (const m of members) if (m.did) membersByDid[m.did] = m;
  const messages = [];
  let inspectedCount = 0;
  const seen = new Set();
  for (const raw of api.messages) {
    inspectedCount += 1;
    if (!raw || typeof raw.type !== "string" || !raw.type) {
      return { ok: false, reason: "Bluesky getMessages returned an untyped message (schema drift)." };
    }
    const msg = mapMessage(raw, convoId, membersByDid, viewerDid);
    if (!msg || seen.has(msg.messageId)) continue;
    seen.add(msg.messageId);
    messages.push(msg);
  }
  // getMessages pages newest first. Return the newest maxItems in chronological order.
  const kept = messages.slice(0, maxItems).reverse();
  const nextCursor = typeof api.cursor === "string" && api.cursor ? api.cursor : null;
  return {
    ok: true,
    inspectedCount,
    output: {
      threadId: convoId,
      url: "https://bsky.app/messages/" + convoId,
      viewerDid,
      participants: members.filter((m) => !m.isViewer).map((m) => ({ handle: m.handle, did: m.did, displayName: m.displayName })),
      isGroup: convo.kind === "group" || members.length > 2,
      name: convo.name || "",
      status: convo.status || "",
      muted: convo.muted === true,
      unreadCount: typeof convo.unreadCount === "number" ? Math.trunc(convo.unreadCount) : null,
      count: kept.length,
      nextCursor,
      hasMore: Boolean(nextCursor),
      messages: kept
    }
  };
}
