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

const CAP = "bluesky.dm.inbox.read@1";

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope for " + CAP + "." };
  }
  if (envelope.mode !== "project_dom") {
    return { ok: false, reason: "Unsupported transform mode for " + CAP + "." };
  }
  const params = envelope.params || {};
  const tab = typeof params.tab === "string" && params.tab.trim() ? params.tab.trim().toLowerCase() : "accepted";
  if (tab !== "accepted" && tab !== "requests") {
    return { ok: false, reason: "Parameter tab must be accepted or requests." };
  }
  const unreadOnly = parseBool(params.unreadOnly);
  if (unreadOnly === null) {
    return { ok: false, reason: "Parameter unreadOnly must be true or false." };
  }
  const maxItems = clampInt(params.maxItems, 20, 1, 100);
  const status = tab === "requests" ? "request" : "accepted";
  const payload = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};

  if (payload.signedOut === true) {
    return { ok: false, reason: "Bluesky session appears signed out." };
  }
  const conflict = viewerConflict(payload);
  if (conflict) return { ok: false, reason: conflict };
  if (payload.requestedStatus !== undefined && payload.requestedStatus !== status) {
    return { ok: false, reason: "Bluesky chat inbox was read for status " + String(payload.requestedStatus) + " instead of " + status + "." };
  }
  const viewerDid = payload.session && isDid(payload.session.did) ? payload.session.did : null;

  const api = payload.api && typeof payload.api === "object" ? payload.api : null;
  if (api && api.status === 200 && api.hasConvosArray === true && Array.isArray(api.convos)) {
    if (!viewerDid) {
      return { ok: false, reason: "Bluesky chat session DID is missing from the listConvos read." };
    }
    const items = [];
    let inspectedCount = 0;
    const seen = new Set();
    for (const c of api.convos) {
      inspectedCount += 1;
      if (!c || !isConvoId(c.id) || !Array.isArray(c.members)) {
        return { ok: false, reason: "Bluesky listConvos returned a conversation without an id or members (schema drift)." };
      }
      if (seen.has(c.id)) continue;
      seen.add(c.id);
      if (c.status && c.status !== status) {
        return { ok: false, reason: "Bluesky listConvos returned a " + c.status + " conversation for the " + tab + " tab." };
      }
      const members = c.members.map((m) => mapMember(m, viewerDid));
      if (!members.some((m) => m.isViewer)) {
        return { ok: false, reason: "Bluesky listConvos returned conversation " + c.id + " without the signed-in account as a member." };
      }
      const unreadCount = typeof c.unreadCount === "number" && c.unreadCount >= 0 ? Math.trunc(c.unreadCount) : 0;
      if (unreadOnly && unreadCount === 0) continue;
      const membersByDid = {};
      for (const m of members) if (m.did) membersByDid[m.did] = m;
      const last = c.lastMessage ? mapMessage(c.lastMessage, c.id, membersByDid, viewerDid) : null;
      items.push({
        threadId: c.id,
        url: "https://bsky.app/messages/" + c.id,
        participants: members.filter((m) => !m.isViewer).map((m) => ({ handle: m.handle, did: m.did, displayName: m.displayName })),
        isGroup: c.kind === "group" || members.length > 2,
        name: c.name || "",
        lastMessage: last ? {
          messageId: last.messageId,
          sender: last.sender,
          text: last.text,
          deliveredAtMs: last.deliveredAtMs,
          isFromViewer: last.isFromViewer,
          deleted: last.deleted
        } : null,
        unreadCount,
        muted: c.muted === true,
        status: c.status || status,
        source: "xrpc"
      });
    }
    const sliced = items.slice(0, maxItems);
    const nextCursor = typeof api.cursor === "string" && api.cursor ? api.cursor : null;
    return {
      ok: true,
      inspectedCount,
      output: {
        tab,
        unreadOnly,
        viewerDid,
        count: sliced.length,
        nextCursor,
        hasMore: Boolean(nextCursor),
        source: "xrpc",
        items: sliced
      }
    };
  }

  const dom = payload.dom && typeof payload.dom === "object" ? payload.dom : null;
  if (!dom || dom.containerFound !== true || !Array.isArray(dom.rows)) {
    return { ok: false, reason: "Missing Bluesky chat listConvos response and chat list container." };
  }
  const pathname = decodePathname(payload.pathname || "").toLowerCase().replace(/\/+$/, "");
  const expectedPath = tab === "requests" ? "/messages/inbox" : "/messages";
  if (pathname !== expectedPath) {
    return { ok: false, reason: "Bluesky tab pathname is not " + expectedPath + "." };
  }
  if (unreadOnly) {
    return { ok: false, reason: "unreadOnly needs the Bluesky chat API; the chat list page does not expose unread counts." };
  }
  if (typeof params.cursor === "string" && params.cursor.trim()) {
    return { ok: false, reason: "cursor needs the Bluesky chat API; the chat list page cannot continue from a cursor." };
  }
  const items = [];
  const seen = new Set();
  for (const row of dom.rows) {
    if (!row || !isConvoId(row.convoId) || seen.has(row.convoId)) continue;
    seen.add(row.convoId);
    const handle = typeof row.handle === "string" && isCanonicalBskyHandle(row.handle.toLowerCase()) ? row.handle.toLowerCase() : "";
    const title = typeof row.title === "string" ? row.title.trim() : "";
    items.push({
      threadId: row.convoId,
      url: "https://bsky.app/messages/" + row.convoId,
      participants: handle || title ? [{ handle, did: null, displayName: title }] : [],
      isGroup: null,
      name: handle ? "" : title,
      lastMessage: row.snippet ? {
        messageId: null,
        sender: null,
        text: String(row.snippet),
        deliveredAtMs: null,
        isFromViewer: null,
        deleted: false,
        timeLabel: typeof row.timeLabel === "string" ? row.timeLabel : ""
      } : null,
      unreadCount: null,
      muted: null,
      status,
      source: "dom"
    });
  }
  if (dom.rows.length && !items.length) {
    return { ok: false, reason: "Bluesky chat list rows did not carry conversation ids (schema drift)." };
  }
  const sliced = items.slice(0, maxItems);
  return {
    ok: true,
    inspectedCount: dom.rows.length,
    output: {
      tab,
      unreadOnly,
      viewerDid,
      count: sliced.length,
      nextCursor: null,
      // The page renders a virtualized list, so fewer rows than maxItems does not prove the inbox ends here.
      hasMore: items.length > sliced.length ? true : null,
      source: "dom",
      items: sliced
    }
  };
}
