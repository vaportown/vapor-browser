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

function unwrapNetworkBodies(payload) {
  if (payload === null || typeof payload !== "object") return [];
  if (Array.isArray(payload)) {
    const out = [];
    for (const item of payload) {
      if (!item || typeof item !== "object") continue;
      if ("body" in item && ("url" in item || "status" in item || "sequence" in item)) {
        if (item.body && typeof item.body === "object") out.push(item.body);
      } else if (typeof item.responseBody === "string") {
        try {
          const parsed = JSON.parse(item.responseBody);
          if (parsed && typeof parsed === "object") out.push(parsed);
        } catch (_) {}
      } else {
        out.push(item);
      }
    }
    return out;
  }
  return [payload];
}

function parseNonNegativeInt(raw) {
  if (typeof raw === "number") {
    return Number.isFinite(raw) && raw >= 0 ? Math.min(Number.MAX_SAFE_INTEGER, Math.round(raw)) : 0;
  }
  if (typeof raw !== "string") return 0;
  const cleaned = raw.trim().replace(/,/g, "");
  if (!cleaned) return 0;
  const n = Number(cleaned);
  return Number.isFinite(n) && n >= 0 ? Math.min(Number.MAX_SAFE_INTEGER, Math.round(n)) : 0;
}

function parseCtrRatio(raw) {
  if (typeof raw === "number") {
    if (!Number.isFinite(raw) || raw < 0) return 0;
    return Math.round(raw * 1000000) / 1000000;
  }
  if (typeof raw !== "string") return 0;
  const trimmed = raw.trim().replace(/,/g, "");
  if (!trimmed) return 0;
  if (trimmed.endsWith("%")) {
    const pct = Number(trimmed.slice(0, -1).trim());
    if (!Number.isFinite(pct) || pct < 0) return 0;
    return Math.round((pct / 100) * 1000000) / 1000000;
  }
  const ratio = Number(trimmed);
  if (!Number.isFinite(ratio) || ratio < 0) return 0;
  return Math.round(ratio * 1000000) / 1000000;
}

function parsePositionNumber(raw) {
  if (typeof raw === "number") {
    if (!Number.isFinite(raw) || raw < 0) return 0;
    return Math.round(raw * 100) / 100;
  }
  if (typeof raw !== "string") return 0;
  const cleaned = raw.trim().replace(/,/g, "");
  const num = Number(cleaned);
  if (!Number.isFinite(num) || num < 0) return 0;
  return Math.round(num * 100) / 100;
}

function findGscRows(body) {
  if (!body || typeof body !== "object") return null;
  if (Array.isArray(body.rows)) return body.rows;
  if (Array.isArray(body.queries)) return body.queries;
  if (body.data && typeof body.data === "object") {
    if (Array.isArray(body.data.rows)) return body.data.rows;
    if (Array.isArray(body.data.queries)) return body.data.queries;
  }
  return null;
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const maxRows = clampInt(params.maxRows, 25, 1, 500);

  if (envelope.mode === "project_network") {
    const bodies = unwrapNetworkBodies(envelope.payload);
    let foundContainer = false;
    let inspectedCount = 0;
    const seen = new Set();
    const queries = [];

    for (const body of bodies) {
      const rows = findGscRows(body);
      if (!rows) continue;
      foundContainer = true;
      for (const row of rows) {
        inspectedCount += 1;
        if (!row || typeof row !== "object") continue;
        const keyFromArray = Array.isArray(row.keys) && typeof row.keys[0] === "string" ? row.keys[0] : "";
        const query = String(row.query || keyFromArray || "").trim();
        if (!query || seen.has(query)) continue;
        seen.add(query);
        queries.push({
          query,
          clicks: parseNonNegativeInt(row.clicks),
          impressions: parseNonNegativeInt(row.impressions),
          ctr: parseCtrRatio(row.ctr),
          position: parsePositionNumber(row.position)
        });
      }
    }

    if (!foundContainer || (inspectedCount && !queries.length)) {
      return { ok: false, reason: "Missing Search Console query rows container in network payload." };
    }

    return {
      ok: true,
      inspectedCount,
      output: {
        queries: queries.slice(0, maxRows)
      }
    };
  }

  if (envelope.mode === "project_dom") {
    const dom = envelope.payload;
    if (dom && typeof dom === "object" && dom.unverifiedProperty === true) {
      return { ok: false, reason: "Google Search Console property is not verified for this signed-in account." };
    }
    if (!dom || typeof dom !== "object" || dom.containerFound === false || !Array.isArray(dom.headers) || !Array.isArray(dom.rows)) {
      return { ok: false, reason: "Missing Search Console query table in DOM payload." };
    }
    const headers = dom.headers.map((h) => String(h || "").trim().toLowerCase());
    const idxQuery = headers.findIndex((h) => h.includes("quer") || h === "keyword");
    if (idxQuery === -1) {
      return { ok: false, reason: "Query column header not found in Search Console DOM table." };
    }
    const idxClicks = headers.findIndex((h) => h.includes("click"));
    const idxImpressions = headers.findIndex((h) => h.includes("impression"));
    const idxCtr = headers.findIndex((h) => h.includes("ctr"));
    const idxPosition = headers.findIndex((h) => h.includes("position"));

    const seen = new Set();
    const queries = [];
    for (const cells of dom.rows) {
      if (!Array.isArray(cells)) continue;
      const query = String(cells[idxQuery] || "").trim();
      if (!query || seen.has(query)) continue;
      seen.add(query);
      queries.push({
        query,
        clicks: idxClicks >= 0 ? parseNonNegativeInt(cells[idxClicks]) : 0,
        impressions: idxImpressions >= 0 ? parseNonNegativeInt(cells[idxImpressions]) : 0,
        ctr: idxCtr >= 0 ? parseCtrRatio(cells[idxCtr]) : 0,
        position: idxPosition >= 0 ? parsePositionNumber(cells[idxPosition]) : 0
      });
    }

    if (dom.rows.length && !queries.length) {
      return { ok: false, reason: "Search Console returned unrecognized query rows." };
    }
    return {
      ok: true,
      inspectedCount: dom.rows.length,
      output: {
        queries: queries.slice(0, maxRows)
      }
    };
  }

  if (envelope.mode === "build_fetch") {
    return { ok: false, reason: "Warm fetch is disabled for gsc.performance.queries@1." };
  }

  return { ok: false, reason: "Unsupported transform mode." };
}
