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

function sameKey(kind, value) {
  return kind === "keyword" ? String(value).trim().toLowerCase() : normalizeTarget(value);
}

function wantMode(params) {
  return typeof params.mode === "string" && params.mode.trim() ? params.mode.trim().toLowerCase() : "subdomains";
}

function wantCountryParam(params) {
  const c = typeof params.country === "string" ? params.country.trim().toLowerCase() : "";
  return /^[a-z]{2}$/.test(c) ? c : "";
}

function checkSignal(values, want, label, required) {
  if (values.size > 1) return "Ahrefs responses disagree about the " + label + ".";
  if (values.size === 0) return required ? "Ahrefs did not identify the " + label + " for this report." : null;
  if (want && !values.has(want)) return "Ahrefs shows a different " + label + " than requested.";
  return null;
}

function runListNetwork(envelope, params, cfg) {
  const entries = unwrapNetworkEntries(envelope.payload);
  const targets = new Set();
  const modes = new Set();
  const countries = new Set();
  let found = false;
  let inspectedCount = 0;
  const items = [];
  const seen = new Set();
  let extra = {};
  for (const entry of entries) {
    const name = endpointName(entry.url);
    if (!cfg.endpoints.includes(name)) continue;
    const result = ahrefsResult(entry.body);
    if (!result.ok) {
      return { ok: false, reason: "Ahrefs refused the report" + (result.code ? " (" + result.code + ")." : ".") };
    }
    const page = cfg.read(name, entry, result.value, params);
    if (page === null) continue;
    if (page.reject) return { ok: false, reason: page.reject };
    if (page.target) targets.add(sameKey(cfg.targetParam, page.target));
    if (page.mode) modes.add(String(page.mode).toLowerCase());
    if (page.country) countries.add(String(page.country).toLowerCase());
    if (page.extra) extra = Object.assign(extra, page.extra);
    if (!Array.isArray(page.rows)) continue;
    found = true;
    for (const row of page.rows) {
      inspectedCount += 1;
      const item = cfg.row(row, page, params);
      if (!item) {
        return { ok: false, reason: "Ahrefs returned unrecognized " + cfg.label + " rows." };
      }
      if (item.skip) continue;
      const key = cfg.key(item);
      if (seen.has(key)) continue;
      seen.add(key);
      items.push(item);
    }
  }
  if (!found) {
    return { ok: false, reason: "Missing Ahrefs " + cfg.label + " rows in network payload." };
  }
  if (cfg.validate) {
    const reason = cfg.validate(items, params);
    if (reason) return { ok: false, reason };
  }
  const wantTarget = typeof params[cfg.targetParam] === "string" ? sameKey(cfg.targetParam, params[cfg.targetParam]) : "";
  const problem =
    checkSignal(targets, wantTarget, cfg.targetParam, true) ||
    (cfg.checkMode ? checkSignal(modes, wantMode(params), "mode", true) : null) ||
    (cfg.checkCountry ? checkSignal(countries, wantCountryParam(params), "country", cfg.checkCountry === "required") : null);
  if (problem) return { ok: false, reason: problem };
  return { ok: true, inspectedCount, output: cfg.output(items, extra, params) };
}

function runListDom(envelope, params, cfg) {
  const dom = envelope.payload;
  const stop = domPreamble(dom, params, cfg.targetParam);
  if (stop) return stop;
  if (cfg.checkMode) {
    const mode = typeof dom.mode === "string" ? dom.mode.trim().toLowerCase() : "";
    if (!mode) return { ok: false, reason: "Ahrefs did not identify the mode for this report." };
    if (mode !== wantMode(params)) return { ok: false, reason: "Ahrefs shows a different mode than requested." };
  }
  const domCountry = cfg.domCheckCountry !== undefined ? cfg.domCheckCountry : cfg.checkCountry;
  if (domCountry && wantCountryParam(params)) {
    const country = typeof dom.country === "string" ? dom.country.trim().toLowerCase() : "";
    if (!country && domCountry === "required") return { ok: false, reason: "Ahrefs did not identify the country for this report." };
    if (country && country !== wantCountryParam(params)) return { ok: false, reason: "Ahrefs shows a different country than requested." };
  }
  if (cfg.domGuard) {
    const reason = cfg.domGuard(dom, params);
    if (reason) return { ok: false, reason };
  }
  const { headers, rows } = domTable(dom);
  const idx = {};
  for (const [field, names] of Object.entries(cfg.domColumns)) idx[field] = domHeaderIndex(headers, names);
  if (idx[cfg.domKeyField] < 0) {
    return { ok: false, reason: cfg.domMissingReason };
  }
  const items = [];
  const seen = new Set();
  const hrefs = Array.isArray(dom.hrefs) ? dom.hrefs : [];
  for (let rowIndex = 0; rowIndex < rows.length; rowIndex += 1) {
    const cells = rows[rowIndex];
    const unrecognized = { ok: false, reason: "Ahrefs returned unrecognized " + cfg.label + " rows." };
    if (!Array.isArray(cells) || !cells.every((c) => typeof c === "string")) return unrecognized;
    const offset = Math.max(0, cells.length - headers.length);
    const get = (field) => domCell(cells, offset, idx[field]);
    const rowHrefs = Array.isArray(hrefs[rowIndex]) ? hrefs[rowIndex] : [];
    const href = (field) => {
      const v = domCell(rowHrefs, offset, idx[field]);
      return v && /^https?:\/\//.test(v) ? v : null;
    };
    const item = cfg.domRow(get, params, href, cells, rowHrefs);
    if (!item) return unrecognized;
    if (item.skip) continue;
    const key = cfg.key(item);
    if (seen.has(key)) continue;
    seen.add(key);
    items.push(item);
  }
  if (cfg.validate) {
    const reason = cfg.validate(items, params);
    if (reason) return { ok: false, reason };
  }
  const extra = cfg.domExtra ? cfg.domExtra(dom, params) : {};
  return { ok: true, inspectedCount: rows.length, output: cfg.output(items, extra, params) };
}

function dispatch(envelope, cfg, id) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  if (envelope.mode === "project_network" && cfg.endpoints) return runListNetwork(envelope, params, cfg);
  if (envelope.mode === "project_dom") return runListDom(envelope, params, cfg);
  if (envelope.mode === "build_fetch") {
    return { ok: false, reason: "Warm fetch is disabled for " + id + "." };
  }
  if (envelope.mode === "project_network") {
    return { ok: false, reason: id + " reads the page table only." };
  }
  return { ok: false, reason: "Unsupported transform mode." };
}

function siteScope(params) {
  return {
    target: typeof params.target === "string" ? params.target.trim() : "",
    mode: wantMode(params)
  };
}

function argsMode(input) {
  if (!input || typeof input !== "object") return "";
  const args = input.args && typeof input.args === "object" ? input.args : input;
  if (typeof args.mode === "string") return args.mode;
  if (args.target && typeof args.target === "object" && typeof args.target.mode === "string") return args.target.mode;
  return "";
}

function argsCountry(input) {
  if (!input || typeof input !== "object") return "";
  const args = input.args && typeof input.args === "object" ? input.args : input;
  return typeof args.country === "string" ? args.country : "";
}

function shapedRows(entry, value, container) {
  const input = decodeAhrefsInput(entry.url);
  let columns = input && input.params ? columnMap(input.params.shape) : null;
  if (!columns && value && Array.isArray(value.signedEnvironment)) {
    for (const env of value.signedEnvironment) {
      if (env && typeof env === "object" && Array.isArray(env.shape)) columns = columnMap(env.shape);
    }
  }
  return { input, columns, rows: container && Array.isArray(container.rows) ? container.rows : null };
}

function pageWindow(items, total, params, fallback) {
  const limit = clampInt(params.maxRows, fallback, 1, 500);
  const returned = items.slice(0, limit);
  const known = typeof total === "number" ? total : items.length;
  return { rows: returned, total: typeof total === "number" ? total : null, hasMore: known > returned.length };
}

function serpCountry(params) {
  return wantCountryParam(params) || "us";
}

function serpUrl(link) {
  const u = link.url;
  if (Array.isArray(u) && u.length >= 2) {
    const inner = u[1];
    if (typeof inner === "string") return inner;
    if (inner && typeof inner === "object") {
      for (const key of ["url", "href", "value", "full"]) {
        if (typeof inner[key] === "string" && /^https?:\/\//.test(inner[key])) return inner[key];
      }
    }
  } else if (typeof u === "string") {
    return u;
  }
  if (typeof link.url_visual === "string" && link.url_visual) {
    return /^https?:\/\//.test(link.url_visual) ? link.url_visual : "https://" + link.url_visual;
  }
  return null;
}

const CFG = {
  label: "SERP",
  targetParam: "keyword",
  checkCountry: "required",
  // The page path carries the country; domGuard checks it.
  domCheckCountry: false,
  endpoints: ["keSerpOverview", "tkGetSerpDates"],
  read(name, entry, value) {
    if (name === "tkGetSerpDates") {
      const input = decodeAhrefsInput(entry.url);
      if (!input || typeof input.keyword !== "string") return null;
      return { target: input.keyword, country: typeof input.country === "string" ? input.country : "" };
    }
    if (!value || typeof value !== "object" || !value.overview || !Array.isArray(value.overview.results)) return null;
    return { rows: value.overview.results, extra: { updatedAt: textOrNull(value.lastUpdate) } };
  },
  row(row) {
    if (!row || typeof row !== "object" || !Array.isArray(row.content) || typeof row.content[0] !== "string") return null;
    const kind = row.content[0];
    // Ad blocks above and below the results carry position 0 and no organic rank.
    if (kind === "paids" && intOrNull(row.pos) === 0) return { skip: true };
    const body = row.content[1] && typeof row.content[1] === "object" ? row.content[1] : {};
    const position = intOrNull(row.pos);
    if (position === null || position < 1) return null;
    let link = null;
    if (Array.isArray(body.link) && body.link[0] === "Some" && body.link[1] && typeof body.link[1] === "object") link = body.link[1];
    if (!link) {
      return { position, type: kind, title: textOrNull(body.title), url: null, domainRating: null, urlRating: null, backlinks: null, referringDomains: null, traffic: null, trafficValue: null, keywords: null, topKeyword: null };
    }
    const m = link.metrics && typeof link.metrics === "object" ? link.metrics : {};
    return {
      position,
      type: kind,
      title: textOrNull(link.title),
      url: serpUrl(link),
      domainRating: decimalOrNull(m.domainRating, 1),
      urlRating: decimalOrNull(m.urlRating, 1),
      backlinks: intOrNull(m.refpages),
      referringDomains: intOrNull(m.domains),
      traffic: intOrNull(m.traffic),
      trafficValue: centsToDollars(m.cost),
      keywords: intOrNull(m.keywords),
      topKeyword: textOrNull(m.topKeyword)
    };
  },
  key: (item) => String(item.position) + " " + item.type,
  domGuard(dom, params) {
    const m = typeof dom.pathname === "string" ? dom.pathname.match(/^\/keywords-explorer\/google\/([a-z]{2})\/overview\/?$/) : null;
    if (!m) return "Ahrefs did not show a Keywords Explorer overview.";
    if (m[1] !== serpCountry(params)) return "Ahrefs shows a different country than requested.";
    return null;
  },
  domKeyField: "result",
  domMissingReason: "Search result column not found in Ahrefs SERP overview table.",
  domColumns: {
    result: ["search result"],
    dr: ["dr"],
    ur: ["ur"],
    backlinks: ["backlinks"],
    domains: ["domains"],
    traffic: ["est. traffic", "traffic"],
    value: ["est. value", "value"],
    keywords: ["keywords"],
    topKeyword: ["top keyword"]
  },
  domRow(get, params, href, cells, rowHrefs) {
    // Rows start with edge cells and the position; SERP features have only position and label.
    const posIndex = cells.slice(0, 3).findIndex((c) => /^\d{1,3}$/.test(c));
    // Ad blocks and sitelink toggles ("2 Top ads", "3 Sitelinks") have no position.
    if (posIndex < 0 && cells.slice(0, 3).some((c) => /^\d+ (top ads?|bottom ads?|ads?|sitelinks?)$/i.test(c))) return { skip: true };
    if (posIndex < 0 || posIndex + 1 >= cells.length) return null;
    const position = Number(cells[posIndex]);
    const cell = cells[posIndex + 1] || "";
    const text = firstUrl(cell);
    const link = rowHrefs[posIndex + 1];
    const url = text ? (typeof link === "string" && /^https?:\/\//.test(link) ? link : text) : null;
    const title = text ? cell.slice(0, cell.indexOf(text)).trim() : cell.trim();
    if (!url) {
      if (!title) return null;
      return { position, type: "feature", title, url: null, domainRating: null, urlRating: null, backlinks: null, referringDomains: null, traffic: null, trafficValue: null, keywords: null, topKeyword: null };
    }
    return {
      position,
      type: "organic",
      title: title || null,
      url,
      domainRating: decimalOrNull(get("dr"), 1),
      urlRating: decimalOrNull(get("ur"), 1),
      backlinks: intOrNull(get("backlinks")),
      referringDomains: intOrNull(get("domains")),
      traffic: intOrNull(get("traffic")),
      trafficValue: decimalOrNull(get("value"), 2),
      keywords: intOrNull(get("keywords")),
      topKeyword: textOrNull(get("topKeyword"))
    };
  },
  output(items, extra, params) {
    const sorted = items.sort((a, b) => a.position - b.position);
    const page = pageWindow(sorted, null, params, 20);
    return {
      keyword: typeof params.keyword === "string" ? params.keyword.trim() : "",
      country: serpCountry(params),
      updatedAt: extra.updatedAt === undefined ? null : extra.updatedAt,
      hasMore: page.hasMore,
      results: page.rows
    };
  }
};

export function transform(envelope) {
  if (envelope && envelope.mode === "project_network") {
    // Two SERP snapshots in one read must be the same snapshot.
    const snapshots = new Set();
    for (const entry of unwrapNetworkEntries(envelope.payload)) {
      if (endpointName(entry.url) !== "keSerpOverview") continue;
      const r = ahrefsResult(entry.body);
      if (r.ok && r.value && typeof r.value === "object") snapshots.add(JSON.stringify(r.value.overview === undefined ? null : r.value.overview));
    }
    if (snapshots.size > 1) {
      return { ok: false, reason: "Ahrefs responses disagree about the SERP." };
    }
  }
  return dispatch(envelope, CFG, "ahrefs.keywords.serp@1");
}
