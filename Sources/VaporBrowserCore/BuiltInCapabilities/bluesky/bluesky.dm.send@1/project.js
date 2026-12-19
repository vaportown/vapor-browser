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
    return "Bluesky chat session login @" + sessionHandle + " does not match the signed-in profile @" + navHandle + ".";
  }
  return "";
}

function codepointLength(text) {
  return Array.from(String(text || "")).length;
}

function describeMember(m) {
  if (!m) return "";
  const at = m.handle ? "@" + m.handle : m.did;
  return m.displayName ? at + " (" + m.displayName + ")" : at;
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "invalid_envelope" };
  }
  const params = envelope.params || {};
  const text = typeof params.text === "string" ? params.text : "";
  const convoIdRaw = typeof params.convoId === "string" ? params.convoId.trim() : "";
  const handleRaw = typeof params.recipientHandle === "string" ? params.recipientHandle.trim() : "";

  if (envelope.mode === "verify_preflight") {
    const payload = envelope.payload || {};
    const dom = payload.dom && typeof payload.dom === "object" ? payload.dom : payload;
    if (!text.trim()) {
      return { ok: false, reason: "Direct message text must not be empty." };
    }
    if (codepointLength(text) > 1000) {
      return { ok: false, reason: "Bluesky direct messages are limited to 1,000 characters." };
    }
    if ((convoIdRaw ? 1 : 0) + (handleRaw ? 1 : 0) !== 1) {
      return { ok: false, reason: "Provide exactly one of convoId or recipientHandle." };
    }
    if (dom.signedOut === true) {
      return { ok: false, reason: "Bluesky session appears signed out." };
    }
    const conflict = viewerConflict(dom);
    if (conflict) return { ok: false, reason: conflict };
    const viewerDid = dom.session && isDid(dom.session.did) ? dom.session.did : "";
    // Checked steps compare the profile link with this handle before each action.
    const viewerHandle = typeof dom.viewerHandle === "string" ? dom.viewerHandle.trim().toLowerCase() : "";
    if (!isCanonicalBskyHandle(viewerHandle)) {
      return { ok: false, reason: "Bluesky did not show the signed-in profile link in this tab." };
    }
    // Readback matches by text within two minutes, so refuse a recent identical message.
    const duplicate = () => dom.recentDuplicate === true
      ? { ok: false, reason: "You sent the same Bluesky message in this conversation in the last 10 minutes." }
      : dom.recentDuplicate === false ? null
        : { ok: false, reason: "Bluesky did not return recent messages, so a repeated message cannot be ruled out." };
    if (!viewerDid || dom.sessionUsable !== true) {
      return { ok: false, reason: "Bluesky chat session is unavailable in this tab; the recipient could not be verified." };
    }

    if (convoIdRaw) {
      if (!isConvoId(convoIdRaw)) {
        return { ok: false, reason: "Parameter convoId must be a Bluesky chat conversation id from bluesky.dm.inbox.read@1." };
      }
      const path = decodePathname(dom.pathname || "").replace(/\/+$/, "");
      if (path !== "/messages/" + convoIdRaw) {
        return { ok: false, reason: "Active Bluesky tab does not show conversation " + convoIdRaw + "." };
      }
      const convo = dom.convo;
      if (dom.convoStatus !== 200 || !convo) {
        return { ok: false, reason: "Bluesky conversation " + convoIdRaw + " could not be loaded for this login." };
      }
      if (convo.id !== convoIdRaw || !Array.isArray(convo.members)) {
        return { ok: false, reason: "Bluesky getConvo returned a different or malformed conversation for " + convoIdRaw + "." };
      }
      const members = convo.members.map((m) => mapMember(m, viewerDid));
      if (!members.some((m) => m.isViewer)) {
        return { ok: false, reason: "Bluesky conversation " + convoIdRaw + " does not list the signed-in person as a member." };
      }
      if (convo.status === "request") {
        return { ok: false, reason: "Bluesky conversation " + convoIdRaw + " is an incoming chat request. Accept it in Bluesky before replying." };
      }
      if (convo.status && convo.status !== "accepted") {
        return { ok: false, reason: "Bluesky conversation " + convoIdRaw + " has status " + convo.status + " and cannot receive messages." };
      }
      const others = members.filter((m) => !m.isViewer);
      if (!others.length) {
        return { ok: false, reason: "Bluesky conversation " + convoIdRaw + " has no other members." };
      }
      if (dom.composerFound !== true || dom.composerDisabled === true) {
        return { ok: false, reason: "Bluesky message composer is not ready or is disabled in conversation " + convoIdRaw + "." };
      }
      const repeated = duplicate();
      if (repeated) return repeated;
      const isGroup = convo.kind === "group" || others.length > 1;
      const target = isGroup
        ? "group " + (convo.name ? "\"" + convo.name + "\" " : "") + "with " + others.slice(0, 5).map(describeMember).join(", ") + (others.length > 5 ? " and " + (others.length - 5) + " more" : "")
        : describeMember(others[0]);
      return {
        ok: true,
        resolved: {
          sendRoute: "convo",
          resolvedViewerHandle: viewerHandle,
          resolvedConvoId: convoIdRaw,
          resolvedRecipientDid: isGroup ? "" : others[0].did,
          resolvedRecipientCount: others.length
        },
        summaryDetail: "Bluesky DM to " + target + " in conversation " + convoIdRaw
      };
    }

    const handle = handleRaw;
    if (!isCanonicalBskyHandle(handle)) {
      return { ok: false, reason: "Parameter recipientHandle must be a lowercase Bluesky handle without @ (for example ada.bsky.social)." };
    }
    const profile = dom.profile;
    if (dom.profileStatus !== 200 || !profile || !isDid(profile.did)) {
      return { ok: false, reason: "Could not resolve Bluesky handle @" + handle + "." };
    }
    if (profile.handle !== handle) {
      return { ok: false, reason: "Bluesky resolved @" + handle + " to a profile with handle @" + String(profile.handle) + "." };
    }
    if (profile.did === viewerDid) {
      return { ok: false, reason: "Cannot send a Bluesky direct message to yourself (@" + handle + ")." };
    }
    if (profile.blocking === true || profile.blockedBy === true) {
      return { ok: false, reason: "A block between you and @" + handle + " prevents direct messages." };
    }
    const avail = dom.availability;
    if (dom.availabilityStatus !== 200 || !avail) {
      return { ok: false, reason: "Could not check whether @" + handle + " accepts Bluesky chats from you." };
    }
    if (avail.canChat !== true) {
      return { ok: false, reason: "@" + handle + " does not accept Bluesky chats from you." };
    }
    const recipient = { handle, did: profile.did, displayName: profile.displayName || "" };
    if (avail.convo) {
      const convo = avail.convo;
      if (!isConvoId(convo.id) || !Array.isArray(convo.members)) {
        return { ok: false, reason: "Bluesky returned a malformed existing conversation with @" + handle + "." };
      }
      const dids = convo.members.map((m) => m && m.did);
      if (!dids.includes(profile.did) || !dids.includes(viewerDid)) {
        return { ok: false, reason: "Bluesky returned an existing conversation that does not include both you and @" + handle + "." };
      }
      if (convo.status === "request") {
        return { ok: false, reason: "@" + handle + " already sent you a chat request. Accept it in Bluesky before replying." };
      }
      const repeated = duplicate();
      if (repeated) return repeated;
      return {
        ok: true,
        resolved: {
          sendRoute: "existing",
          resolvedViewerHandle: viewerHandle,
          resolvedConvoId: convo.id,
          resolvedRecipientDid: profile.did,
          resolvedRecipientCount: 1
        },
        summaryDetail: "Bluesky DM to " + describeMember(recipient) + " [" + profile.did + "] in conversation " + convo.id
      };
    }
    if (dom.urlMatchesProfile !== true) {
      return { ok: false, reason: "Active Bluesky tab URL does not match /profile/" + handle + "." };
    }
    if (dom.session && dom.session.emailConfirmed === false) {
      return { ok: false, reason: "Bluesky requires a verified email address before starting a new chat." };
    }
    if (dom.messageBtnPresent !== true) {
      return { ok: false, reason: "The Message button was not found on @" + handle + "'s Bluesky profile." };
    }
    return {
      ok: true,
      resolved: {
        sendRoute: "profile",
        resolvedViewerHandle: viewerHandle,
        resolvedConvoId: "",
        resolvedRecipientDid: profile.did,
        resolvedRecipientCount: 1
      },
      summaryDetail: "Bluesky DM to " + describeMember(recipient) + " [" + profile.did + "] in a new conversation"
    };
  }

  if (envelope.mode === "verify_readback") {
    const payload = envelope.payload || {};
    const dom = payload.domReadback || payload.dom || payload;
    const errorToast = String(dom.errorToast || "").trim();
    const failed = dom.failedVisible === true;
    const matchCount = typeof dom.matchCount === "number" ? dom.matchCount : 0;
    const threadId = typeof dom.convoId === "string" ? dom.convoId : "";
    const recipientOk = dom.recipientInConvo !== false;
    const confirmed = matchCount === 1 && dom.convoMatches === true && dom.viewerInConvo === true && recipientOk && isConvoId(threadId);

    if (errorToast || failed) {
      if (matchCount > 0) {
        return {
          status: "unknown",
          output: null,
          reason: "Bluesky showed a send failure while a matching message was also found: " + (errorToast || "failed message bubble") + "."
        };
      }
      // A failed bubble can be left from an earlier send, so it never proves this one absent.
      return { status: "unknown", output: null, reason: "Bluesky could not confirm the direct message. " + (errorToast || "A failed message bubble is visible.") };
    }
    if (confirmed) {
      return {
        status: "applied",
        output: {
          sent: true,
          threadId,
          messageId: String(dom.matchedMessageId || ""),
          deliveredAtMs: parseIsoMs(dom.matchedSentAt),
          url: "https://bsky.app/messages/" + threadId
        }
      };
    }
    if (matchCount > 1) {
      return { status: "unknown", output: null, reason: "Several recent messages from you match the text, so this send cannot be told apart." };
    }
    if (matchCount === 1 && dom.recipientInConvo === false) {
      return { status: "unknown", output: null, reason: "A matching message was found in a conversation that does not include the resolved recipient." };
    }
    if (matchCount === 0 && dom.apiStatus === 200 && dom.composerHoldsText === true && dom.convoMatches === true) {
      return { status: "absent", output: null, reason: "The message text is still in the Bluesky composer and the conversation does not contain it." };
    }
    return {
      status: "unknown",
      output: null,
      reason: dom.composerCleared === true
        ? "The Bluesky composer cleared, but the message was not yet visible in the conversation."
        : "Could not verify whether the Bluesky direct message was delivered."
    };
  }

  return { ok: false, reason: "unsupported_mode" };
}
