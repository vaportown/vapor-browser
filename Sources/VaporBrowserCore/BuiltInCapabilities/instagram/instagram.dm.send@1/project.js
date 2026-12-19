const origin = "https://www.instagram.com";
const fail = reason => ({ ok: false, reason });
const digits = value => typeof value === "string" && /^\d{1,40}$/.test(value) ? value : "";
const username = value => typeof value === "string" && /^[\w.]{1,30}$/.test(value) && !/^\.|\.\.|\.$/.test(value);
const clean = value => typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
const threadPath = (pathname, threadId) => typeof pathname === "string" && pathname.replace(/\/$/, "") === "/direct/t/" + threadId;
const pathThread = pathname => typeof pathname === "string" ? pathname.match(/^\/direct\/t\/(\d{1,40})\/?$/)?.[1] ?? "" : "";

function target(params) {
  const rawThread = typeof params.threadId === "string" ? params.threadId.trim() : "";
  const rawHandle = typeof params.recipientHandle === "string" ? params.recipientHandle.trim() : "";
  if (rawThread && rawHandle) return { error: "Provide either threadId or recipientHandle, not both." };
  if (!rawThread && !rawHandle) return { error: "Provide threadId for an existing thread or recipientHandle for a person." };
  if (rawThread && !digits(rawThread)) return { error: "Enter the numeric threadId from instagram.dm.inbox.read@1." };
  if (rawHandle && !username(rawHandle)) return { error: "Enter an Instagram username without @." };
  return { threadId: rawThread, handle: rawHandle.toLowerCase() };
}

function preflight(params, dom) {
  const text = clean(params.text);
  if (!text) return fail("Direct message text must not be empty.");
  if (typeof params.text !== "string" || params.text.length > 1000) return fail("Instagram direct messages are limited to 1,000 characters.");
  const goal = target(params);
  if (goal.error) return fail(goal.error);
  if (dom.signIn === true) return fail("Sign in to Instagram in this profile before sending.");
  if (dom.unavailable === true) return fail("Instagram shows this page as unavailable.");
  if (dom.dialog === true) return fail("Close the open Instagram dialog before sending.");
  if (goal.threadId) {
    if (dom.mode !== "thread" || !threadPath(dom.pathname, goal.threadId)) return fail("Active Instagram tab does not match the requested threadId.");
    const title = clean(dom.title);
    const handles = Array.isArray(dom.headerHandles) ? dom.headerHandles.filter(username) : [];
    if (!title || handles.length > 1) return fail("Instagram did not show one thread title for this conversation.");
    if (dom.composers !== 1 || dom.composerDisabled === true) return fail("The Instagram message composer is not available in this thread.");
    if (dom.composerEmpty !== true) return fail("The Instagram composer already holds a draft. Clear it before sending.");
    if (dom.duplicateVisible !== false) {
      return fail(dom.duplicateVisible === true
        ? "This Instagram thread already shows the same message. Change the text or check the conversation."
        : "Instagram did not report whether this thread already shows the message.");
    }
    const who = handles.length === 1 ? title + " (@" + handles[0] + ")" : title;
    const resolved = { sendMode: "thread", threadTitle: title };
    if (handles.length === 1) resolved.threadHandle = handles[0];
    return { ok: true, resolved, summaryDetail: "Instagram DM to " + who + " in thread " + goal.threadId };
  }
  const handlesShown = Array.isArray(dom.headerHandles) ? dom.headerHandles : [];
  if (dom.mode !== "profile" || clean(dom.pathname).replace(/\/$/, "").toLowerCase() !== "/" + goal.handle ||
      dom.profileHandle !== goal.handle || !handlesShown.includes(goal.handle)) {
    return fail("Active Instagram tab is not the profile of @" + goal.handle + ".");
  }
  if (dom.messageButtons !== 1) return fail("Instagram does not offer a Message button on @" + goal.handle + "'s profile.");
  const name = clean(dom.profileName);
  return {
    ok: true, resolved: { sendMode: "profile", threadTitle: name || goal.handle },
    summaryDetail: "Instagram DM to " + (name ? name + " (@" + goal.handle + ")" : "@" + goal.handle) + " from their profile"
  };
}

function readback(params, dom) {
  const goal = target(params);
  if (goal.error) return { status: "unknown", output: null, reason: goal.error };
  const handles = Array.isArray(dom.headerHandles) ? dom.headerHandles : [];
  const resolvedThread = pathThread(dom.pathname);
  if (goal.threadId && !threadPath(dom.pathname, goal.threadId)) {
    return { status: "unknown", output: null, reason: "Active Instagram tab left the requested thread before readback completed." };
  }
  if (goal.handle && (!resolvedThread || handles.length !== 1 || handles[0] !== goal.handle)) {
    return { status: "unknown", output: null, reason: "Instagram did not open a thread with @" + goal.handle + " before readback completed." };
  }
  // The fill step refused a thread that already showed this text, so one match is the new message.
  const count = Number.isSafeInteger(dom.matchCount) ? dom.matchCount : -1;
  if (count > 1) return { status: "unknown", output: null, reason: "Instagram shows more than one matching message. Check the conversation." };
  const found = dom.messageFound === true && count === 1;
  const cleared = dom.composerPresent === true && dom.composerCleared === true;
  const error = clean(dom.errorAlert);
  if (error) {
    if (found || cleared) return { status: "unknown", output: null, reason: "Instagram showed a send error and a sent message together: " + error };
    // A failure marker can belong to an earlier message. Only text left in the composer shows this send stopped.
    if (dom.composerHoldsText === true) return { status: "absent", output: null, reason: "Instagram rejected the direct message: " + error };
    return { status: "unknown", output: null, reason: "Instagram showed a send failure: " + error };
  }
  // Return can miss the editor. The preflight saw an empty composer, so our text still sitting there
  // with no new bubble after the wait shows the press did not send.
  if (!found && count === 0 && dom.composerHoldsText === true) {
    return { status: "absent", output: null, reason: "Return did not send the Instagram message: the text is still in the composer." };
  }
  if (found && cleared) {
    const output = { sent: true, threadId: resolvedThread, url: origin + "/direct/t/" + resolvedThread + "/" };
    if (goal.handle) output.recipientHandle = goal.handle;
    return { status: "applied", output };
  }
  return {
    status: "unknown", output: null,
    reason: found ? "The message appeared, but the composer did not clear after sending." :
      cleared ? "The composer cleared, but the sent message was not visible yet." : "Could not verify whether the Instagram direct message was sent."
  };
}

export function transform({ mode, params = {}, payload } = {}) {
  if (mode === "verify_preflight") {
    if (payload?.origin !== undefined && payload.origin !== origin) return fail("Use Instagram to send this message.");
    return preflight(params, payload?.dom ?? {});
  }
  if (mode === "verify_readback") return readback(params, payload?.domReadback ?? payload?.dom ?? payload ?? {});
  return fail("unsupported_mode");
}
