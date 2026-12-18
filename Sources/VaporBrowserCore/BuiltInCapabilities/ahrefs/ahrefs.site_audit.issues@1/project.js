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

function unwrapNetworkEntries(payload) {
  if (payload === null || typeof payload !== "object") return [];
  const items = Array.isArray(payload) ? payload : [payload];
  const out = [];
  for (const item of items) {
    if (!item || typeof item !== "object") continue;
    const url = typeof item.url === "string" ? item.url : "";
    if ("body" in item && ("url" in item || "status" in item || "sequence" in item)) {
      if (item.body !== null && item.body !== undefined && typeof item.body === "object") {
        out.push({ url, body: item.body });
      }
    } else if (typeof item.responseBody === "string") {
      try {
        const parsed = JSON.parse(item.responseBody);
        if (parsed !== null && parsed !== undefined && typeof parsed === "object") {
          out.push({ url, body: parsed });
        }
      } catch (_) {}
    }
  }
  return out;
}

// Ahrefs `/v4/*` endpoints answer `["Ok", payload]` or `["Error", detail]`.
function ahrefsResult(body) {
  if (Array.isArray(body) && body.length >= 1 && typeof body[0] === "string") {
    if (body[0] === "Ok" && body.length >= 2) return { ok: true, value: body[1] };
    if (body[0] === "Error") {
      const detail = body[1];
      let code = "";
      if (typeof detail === "string") code = detail;
      else if (Array.isArray(detail) && typeof detail[0] === "string") code = detail[0];
      else if (detail && typeof detail === "object" && typeof detail.code === "string") code = detail.code;
      return { ok: false, code: code.slice(0, 60) };
    }
  }
  return { ok: true, value: body };
}

function endpointName(url) {
  if (typeof url !== "string") return "";
  const m = url.match(/\/v4\/([A-Za-z0-9]+)(?:[?#]|$)/);
  return m ? m[1] : "";
}

function decodeAhrefsInput(url) {
  if (typeof url !== "string") return null;
  const m = url.match(/[?&]input=([^&#]+)/);
  if (!m) return null;
  try {
    const parsed = JSON.parse(decodeURIComponent(m[1]));
    return parsed && typeof parsed === "object" ? parsed : null;
  } catch (_) {
    return null;
  }
}

function parseNumber(raw) {
  if (raw === null || raw === undefined) return null;
  if (typeof raw === "number") return Number.isFinite(raw) ? raw : null;
  if (typeof raw !== "string") return null;
  let cleaned = raw.trim().replace(/^~/, "").replace(/,/g, "").replace(/\u2212/g, "-").replace(/^\+/, "");
  cleaned = cleaned.replace(/^(-?)\$/, "$1").replace(/%$/, "");
  if (!cleaned || cleaned === "-" || cleaned === "\u2014" || /^n\/a$/i.test(cleaned)) return null;
  const m = cleaned.match(/^(-?\d+(?:\.\d+)?)\s*([KkMmBb])?$/);
  if (!m) return null;
  let val = Number(m[1]);
  if (!Number.isFinite(val)) return null;
  const suffix = (m[2] || "").toUpperCase();
  if (suffix === "K") val *= 1000;
  else if (suffix === "M") val *= 1000000;
  else if (suffix === "B") val *= 1000000000;
  return val;
}

function intOrNull(raw) {
  const n = parseNumber(raw);
  if (n === null) return null;
  return Math.max(-Number.MAX_SAFE_INTEGER, Math.min(Number.MAX_SAFE_INTEGER, Math.round(n)));
}

function decimalOrNull(raw, places) {
  const n = parseNumber(raw);
  if (n === null) return null;
  const f = Math.pow(10, places);
  return Math.round(n * f) / f;
}

// Ahrefs reports traffic value and CPC in US cents.
function centsToDollars(raw) {
  const n = parseNumber(raw);
  if (n === null) return null;
  return Math.round(n) / 100;
}

function textOrNull(raw) {
  if (typeof raw !== "string") return null;
  const t = raw.trim();
  return t && t !== "-" && t !== "\u2014" && !/^n\/a$/i.test(t) ? t : null;
}

function normalizeTarget(raw) {
  if (typeof raw !== "string") return "";
  return raw.trim().toLowerCase()
    .replace(/^[a-z][a-z0-9+.-]*:\/\//, "")
    .replace(/^\*\./, "")
    .replace(/\/\*$/, "")
    .replace(/\/+$/, "");
}

function argsTarget(input) {
  if (!input || typeof input !== "object") return "";
  const args = input.args && typeof input.args === "object" ? input.args : input;
  if (typeof args.url === "string") return args.url;
  if (typeof args.target === "string") return args.target;
  if (args.target && typeof args.target === "object" && typeof args.target.url === "string") return args.target.url;
  return "";
}

function fieldKey(fieldName) {
  if (!Array.isArray(fieldName) || fieldName.length < 2) return "";
  const body = fieldName[1];
  if (fieldName[0] === "Direct" && body && Array.isArray(body.field)) {
    return body.field.slice(1).join(".");
  }
  return "";
}

function columnMap(shape) {
  if (!Array.isArray(shape) || shape.length === 0) return null;
  const map = {};
  shape.forEach((col, index) => {
    const key = col && typeof col === "object" ? fieldKey(col.field_name) : "";
    if (key && !(key in map)) map[key] = index;
  });
  return map;
}

function lookupCell(row, columns, key) {
  if (!columns || !(key in columns)) return null;
  const v = row[columns[key]];
  return v === undefined ? null : v;
}

function domHeaderIndex(headers, names) {
  for (const name of names) {
    const idx = headers.findIndex((h) => h === name);
    if (idx >= 0) return idx;
  }
  for (const name of names) {
    // A prefix counts only at a word boundary, so "keyword" never matches "keywords".
    const idx = headers.findIndex((h) => h.startsWith(name + " "));
    if (idx >= 0) return idx;
  }
  return -1;
}

function domCell(cells, offset, idx) {
  if (idx < 0) return null;
  const v = cells[idx + offset];
  return typeof v === "string" ? v : null;
}

function firstUrl(raw) {
  if (typeof raw !== "string") return null;
  const m = raw.match(/https?:\/\/[^\s"'<>]+/);
  return m ? m[0] : null;
}

function domPreamble(dom, params, targetKey) {
  if (!dom || typeof dom !== "object") {
    return { ok: false, reason: "Missing Ahrefs DOM payload." };
  }
  if (dom.signedOut === true) {
    return { ok: false, reason: "Ahrefs shows a sign-in page." };
  }
  if (dom.locked === true) {
    return { ok: false, reason: "The Ahrefs plan for this workspace does not include this report." };
  }
  if (targetKey && typeof params[targetKey] === "string" && params[targetKey].trim()) {
    if (typeof dom[targetKey] !== "string" || !dom[targetKey].trim()) {
      return { ok: false, reason: "Ahrefs did not identify the " + targetKey + " for this report." };
    }
    const want = targetKey === "keyword" ? params[targetKey].trim().toLowerCase() : normalizeTarget(params[targetKey]);
    const got = targetKey === "keyword" ? dom[targetKey].trim().toLowerCase() : normalizeTarget(dom[targetKey]);
    if (want !== got) {
      return { ok: false, reason: "Ahrefs shows a different " + targetKey + " than requested." };
    }
  }
  if (dom.containerFound === false) {
    return { ok: false, reason: "Missing Ahrefs report table in DOM payload." };
  }
  return null;
}

function domTable(dom) {
  const headers = Array.isArray(dom.headers) ? dom.headers.map((h) => String(h || "").trim().toLowerCase()) : [];
  const rows = Array.isArray(dom.rows) ? dom.rows : [];
  return { headers, rows };
}

// Ahrefs labels the most severe level "critical" (shown as Error on the page).
const LEVEL_ORDER = { critical: 0, error: 0, warning: 1, notice: 2 };

function auditWindow(issues, params) {
  const limit = clampInt(params.maxRows, 50, 1, 500);
  return { total: issues.length, hasMore: issues.length > limit, issues: issues.slice(0, limit) };
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const projectId = String(params.projectId || "").trim();

  if (envelope.mode === "project_network") {
    const entries = unwrapNetworkEntries(envelope.payload);
    let issuesBody = null;
    const diffs = {};
    const projects = new Set();
    let projectName = null;
    for (const entry of entries) {
      const name = endpointName(entry.url);
      if (!["saGetProjectIssues", "saGetDiffsByIssues", "saGetProject"].includes(name)) continue;
      const result = ahrefsResult(entry.body);
      if (!result.ok) {
        return { ok: false, reason: "Ahrefs refused the report" + (result.code ? " (" + result.code + ")." : ".") };
      }
      const value = result.value;
      if (name === "saGetProject") {
        if (value && typeof value === "object" && (typeof value.id === "string" || typeof value.id === "number")) {
          projects.add(String(value.id));
          if (typeof value.name === "string") projectName = value.name;
        }
      } else if (name === "saGetDiffsByIssues" && Array.isArray(value)) {
        for (const d of value) {
          if (d && typeof d === "object" && typeof d.id === "string") diffs[d.id] = d;
        }
      } else if (name === "saGetProjectIssues" && Array.isArray(value)) {
        if (issuesBody !== null) return { ok: false, reason: "Ahrefs returned more than one issue list for this page." };
        issuesBody = value;
      }
    }
    if (projects.size > 1) {
      return { ok: false, reason: "Ahrefs responses disagree about the Site Audit project." };
    }
    if (projects.size === 0) {
      return { ok: false, reason: "Ahrefs did not identify the Site Audit project for this report." };
    }
    if (!projects.has(projectId)) {
      return { ok: false, reason: "Ahrefs shows a different Site Audit project than requested." };
    }
    if (issuesBody === null) {
      return { ok: false, reason: "Missing Ahrefs Site Audit issues in network payload." };
    }
    const issues = [];
    for (const entry of issuesBody) {
      const issue = entry && typeof entry === "object" && entry.issue && typeof entry.issue === "object" ? entry.issue : null;
      const props = issue && issue.props && typeof issue.props === "object" ? issue.props : {};
      const name = issue ? textOrNull(props.name) : null;
      const issueId = issue ? textOrNull(issue.issue_id) : null;
      if (!name || !issueId || typeof entry.count !== "number" || !Number.isInteger(entry.count) || entry.count < 0) {
        return { ok: false, reason: "Ahrefs returned unrecognized Site Audit issue rows." };
      }
      if (entry.count === 0 || issue.is_active === false) continue;
      const d = diffs[issueId] || {};
      issues.push({
        issueId,
        name,
        importance: textOrNull(props.level),
        category: textOrNull(props.ai_category),
        affectedUrls: entry.count,
        change: intOrNull(d.delta),
        added: intOrNull(d.added),
        newUrls: intOrNull(d.new_),
        removed: intOrNull(d.removed),
        missing: intOrNull(d.missing)
      });
    }
    issues.sort((a, b) => {
      const la = a.importance in LEVEL_ORDER ? LEVEL_ORDER[a.importance] : 3;
      const lb = b.importance in LEVEL_ORDER ? LEVEL_ORDER[b.importance] : 3;
      return la - lb || (b.affectedUrls || 0) - (a.affectedUrls || 0) || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
    });
    const page = auditWindow(issues, params);
    return {
      ok: true,
      inspectedCount: issuesBody.length,
      output: { projectId, projectName, total: page.total, hasMore: page.hasMore, issues: page.issues }
    };
  }

  if (envelope.mode === "project_dom") {
    const dom = envelope.payload;
    const stop = domPreamble(dom, params, "");
    if (stop) return stop;
    const m = typeof dom.pathname === "string" ? dom.pathname.match(/^\/site-audit\/(\d+)\/issues\/?$/) : null;
    if (!m) return { ok: false, reason: "Ahrefs did not show a Site Audit issues report." };
    if (m[1] !== projectId) {
      return { ok: false, reason: "Ahrefs shows a different Site Audit project than requested." };
    }
    const { headers, rows } = domTable(dom);
    const idxName = domHeaderIndex(headers, ["issue", "issue name", "name"]);
    if (idxName < 0) {
      return { ok: false, reason: "Issue column not found in Ahrefs Site Audit table." };
    }
    const idxImportance = domHeaderIndex(headers, ["importance", "level"]);
    const idxCount = domHeaderIndex(headers, ["crawled", "urls", "affected", "count"]);
    const idxChange = domHeaderIndex(headers, ["change"]);
    const idxAdded = domHeaderIndex(headers, ["added"]);
    const idxNew = domHeaderIndex(headers, ["new"]);
    const idxRemoved = domHeaderIndex(headers, ["removed"]);
    const idxMissing = domHeaderIndex(headers, ["missing"]);
    const unrecognized = { ok: false, reason: "Ahrefs returned unrecognized Site Audit issue rows." };
    const issues = [];
    for (const cells of rows) {
      if (!Array.isArray(cells) || !cells.every((c) => typeof c === "string")) return unrecognized;
      const offset = Math.max(0, cells.length - headers.length);
      const name = textOrNull(domCell(cells, offset, idxName));
      if (!name) return unrecognized;
      const affected = intOrNull(domCell(cells, offset, idxCount));
      if (affected === null) {
        // Category rows (for example Internal pages) carry only a name.
        if (cells.filter((c) => c.trim()).length === 1) continue;
        return unrecognized;
      }
      const level = (domCell(cells, offset, idxImportance) || "").toLowerCase();
      issues.push({
        issueId: null,
        name,
        importance: /error|critical/.test(level) ? "critical" : /warning/.test(level) ? "warning" : /notice/.test(level) ? "notice" : null,
        category: null,
        affectedUrls: affected,
        change: intOrNull(domCell(cells, offset, idxChange)),
        added: intOrNull(domCell(cells, offset, idxAdded)),
        newUrls: intOrNull(domCell(cells, offset, idxNew)),
        removed: intOrNull(domCell(cells, offset, idxRemoved)),
        missing: intOrNull(domCell(cells, offset, idxMissing))
      });
    }
    const page = auditWindow(issues, params);
    return { ok: true, inspectedCount: rows.length, output: { projectId, projectName: null, total: page.total, hasMore: page.hasMore, issues: page.issues } };
  }

  if (envelope.mode === "build_fetch") {
    return { ok: false, reason: "Warm fetch is disabled for ahrefs.site_audit.issues@1." };
  }
  return { ok: false, reason: "Unsupported transform mode." };
}
