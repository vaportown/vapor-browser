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

function readMetric(obj, key) {
  if (!obj || typeof obj !== "object") return null;
  const v = obj[key];
  if (v && typeof v === "object" && "value" in v) return v.value;
  return v === undefined ? null : v;
}

function overviewArgs(input) {
  if (!input || typeof input !== "object") return { target: "", mode: "" };
  const args = input.args && typeof input.args === "object" ? input.args : input;
  return {
    target: typeof args.url === "string" ? args.url : typeof args.target === "string" ? args.target : "",
    mode: typeof args.mode === "string" ? args.mode : ""
  };
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const target = typeof params.target === "string" ? params.target.trim() : "";
  const mode = typeof params.mode === "string" && params.mode.trim() ? params.mode.trim().toLowerCase() : "subdomains";
  const blank = () => ({
    target, mode, domainRating: null, ahrefsRank: null, urlRating: null, backlinks: null, referringDomains: null,
    organicKeywords: null, organicTraffic: null, organicTrafficValue: null
  });

  if (envelope.mode === "project_network") {
    const entries = unwrapNetworkEntries(envelope.payload);
    const out = blank();
    const targets = new Set();
    const modes = new Set();
    let inspectedCount = 0;
    const endpoints = ["seGetDomainRating", "seGetUrlRating", "seBacklinksStats", "seGetMetrics"];
    for (const entry of entries) {
      const name = endpointName(entry.url);
      if (!endpoints.includes(name)) continue;
      const result = ahrefsResult(entry.body);
      if (!result.ok) {
        return { ok: false, reason: "Ahrefs refused the report" + (result.code ? " (" + result.code + ")." : ".") };
      }
      const value = result.value;
      if (!value || typeof value !== "object" || Array.isArray(value)) continue;
      let used = false;
      if (name === "seGetDomainRating" && value.domainRating !== undefined) {
        out.domainRating = decimalOrNull(readMetric(value, "domainRating"), 1);
        out.ahrefsRank = intOrNull(readMetric(value, "ahrefsRank"));
        used = out.domainRating !== null;
      } else if (name === "seGetUrlRating" && value.urlRating !== undefined) {
        out.urlRating = decimalOrNull(readMetric(value, "urlRating"), 1);
        used = out.urlRating !== null;
      } else if (name === "seBacklinksStats" && value.backlinks && value.refdomains) {
        out.backlinks = intOrNull(readMetric(value.backlinks, "current"));
        out.referringDomains = intOrNull(readMetric(value.refdomains, "current"));
        used = out.backlinks !== null || out.referringDomains !== null;
      } else if (name === "seGetMetrics" && value.organic && typeof value.organic === "object") {
        out.organicKeywords = intOrNull(readMetric(value.organic, "keywords"));
        out.organicTraffic = intOrNull(readMetric(value.organic, "traffic"));
        out.organicTrafficValue = centsToDollars(readMetric(value.organic, "cost"));
        used = out.organicKeywords !== null || out.organicTraffic !== null;
      }
      if (!used) continue;
      // Every metric must name the target and mode it describes.
      const scope = overviewArgs(decodeAhrefsInput(entry.url));
      if (!scope.target || !scope.mode) {
        return { ok: false, reason: "Ahrefs did not identify the target for this report." };
      }
      targets.add(normalizeTarget(scope.target));
      modes.add(scope.mode.toLowerCase());
      inspectedCount += 1;
    }
    if (!inspectedCount || out.domainRating === null) {
      return { ok: false, reason: "Missing Ahrefs Site Explorer overview metrics in network payload." };
    }
    if (targets.size > 1) {
      return { ok: false, reason: "Ahrefs responses disagree about the target." };
    }
    if (!targets.has(normalizeTarget(target))) {
      return { ok: false, reason: "Ahrefs shows a different target than requested." };
    }
    if (modes.size > 1) {
      return { ok: false, reason: "Ahrefs responses disagree about the mode." };
    }
    if (!modes.has(mode)) {
      return { ok: false, reason: "Ahrefs shows a different mode than requested." };
    }
    return { ok: true, inspectedCount, output: out };
  }

  if (envelope.mode === "project_dom") {
    const dom = envelope.payload;
    const stop = domPreamble(dom, params, "target");
    if (stop) return stop;
    const pageMode = typeof dom.mode === "string" ? dom.mode.trim().toLowerCase() : "";
    if (!pageMode) return { ok: false, reason: "Ahrefs did not identify the mode for this report." };
    if (pageMode !== mode) return { ok: false, reason: "Ahrefs shows a different mode than requested." };
    const metrics = dom.metrics && typeof dom.metrics === "object" ? dom.metrics : {};
    const out = blank();
    out.domainRating = decimalOrNull(metrics.domainRating, 1);
    out.ahrefsRank = intOrNull(metrics.ahrefsRank);
    out.urlRating = decimalOrNull(metrics.urlRating, 1);
    out.backlinks = intOrNull(metrics.backlinks);
    out.referringDomains = intOrNull(metrics.referringDomains);
    out.organicKeywords = intOrNull(metrics.organicKeywords);
    out.organicTraffic = intOrNull(metrics.organicTraffic);
    out.organicTrafficValue = decimalOrNull(metrics.organicTrafficValue, 2);
    if (out.domainRating === null || out.domainRating < 0 || out.domainRating > 100) {
      return { ok: false, reason: "Domain Rating card not found in Ahrefs Site Explorer overview." };
    }
    return { ok: true, inspectedCount: 1, output: out };
  }

  if (envelope.mode === "build_fetch") {
    return { ok: false, reason: "Warm fetch is disabled for ahrefs.site.overview@1." };
  }
  return { ok: false, reason: "Unsupported transform mode." };
}
