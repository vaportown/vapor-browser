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
    } else {
      out.push({ url, body: item });
    }
  }
  return out;
}

function unwrapOkTuple(body) {
  if (Array.isArray(body) && body.length >= 2 && body[0] === "Ok") {
    return body[1];
  }
  return null;
}

function decodeAhrefsInputParam(url) {
  if (typeof url !== "string") return null;
  const m = url.match(/[?&]input=([^&]+)/);
  if (!m) return null;
  try {
    const parsed = JSON.parse(decodeURIComponent(m[1]));
    return parsed && typeof parsed === "object" ? parsed : null;
  } catch (_) {
    return null;
  }
}

function parseMetricInt(raw) {
  if (raw === null || raw === undefined) return null;
  if (typeof raw === "number") {
    return Number.isFinite(raw) && raw >= 0 ? Math.min(Number.MAX_SAFE_INTEGER, Math.round(raw)) : null;
  }
  if (typeof raw !== "string") return null;
  const cleaned = raw.trim().replace(/^~/, "").replace(/,/g, "");
  if (!cleaned || cleaned === "-" || cleaned.toLowerCase() === "n/a") return null;
  const m = cleaned.match(/^(\d+(?:\.\d+)?)\s*([KkMmBb])?$/);
  if (!m) return null;
  let val = Number(m[1]);
  if (!Number.isFinite(val) || val < 0) return null;
  const suffix = (m[2] || "").toUpperCase();
  if (suffix === "K") val *= 1000;
  else if (suffix === "M") val *= 1000000;
  else if (suffix === "B") val *= 1000000000;
  return Math.min(Number.MAX_SAFE_INTEGER, Math.round(val));
}

function parseCurrencyNumber(raw) {
  if (raw === null || raw === undefined) return null;
  if (typeof raw === "number") {
    return Number.isFinite(raw) && raw >= 0 ? Math.round(raw * 100) / 100 : null;
  }
  if (typeof raw !== "string") return null;
  const cleaned = raw.trim().replace(/^\$/, "").replace(/,/g, "");
  if (!cleaned || cleaned === "-" || cleaned.toLowerCase() === "n/a") return null;
  const num = Number(cleaned);
  if (!Number.isFinite(num) || num < 0) return null;
  return Math.round(num * 100) / 100;
}

function normalizeParentTopic(raw) {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed || trimmed === "-" || trimmed.toLowerCase() === "n/a") return null;
  return trimmed;
}

function findKeywordRows(body) {
  if (!body || typeof body !== "object") return null;
  if (Array.isArray(body.keywords)) return body.keywords;
  if (Array.isArray(body.rows)) return body.rows;
  if (body.data && typeof body.data === "object") {
    if (Array.isArray(body.data.keywords)) return body.data.keywords;
    if (Array.isArray(body.data.rows)) return body.data.rows;
    if (Array.isArray(body.data.ideas)) return body.data.ideas;
  }
  return null;
}

export function transform(envelope) {
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, reason: "Invalid transform envelope." };
  }
  const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
  const defaultCountry = typeof params.country === "string" && params.country.trim().length > 0
    ? params.country.trim().toLowerCase()
    : "us";
  const maxRows = clampInt(params.maxRows, 25, 1, 500);

  if (envelope.mode === "project_network") {
    const entries = unwrapNetworkEntries(envelope.payload);
    let foundContainer = false;
    let resolvedCountry = defaultCountry;
    let inspectedCount = 0;
    const seen = new Set();
    const keywords = [];

    // Track live Ahrefs `/v4/ke*` tuple endpoints (`["Ok", {...}]`).
    let primaryKeyword = typeof params.keyword === "string" ? params.keyword.trim() : "";
    let primaryVolume = null;
    let primaryDifficulty = null;
    let primaryCpc = null;
    let primaryClicks = null;
    let primaryParentTopic = null;
    let foundAhrefsV4 = false;
    const v4Ideas = [];

    for (const entry of entries) {
      const url = entry.url || "";
      const body = entry.body;

      const inputObj = decodeAhrefsInputParam(url);
      if (inputObj) {
        if (!primaryKeyword && typeof inputObj.keyword === "string" && inputObj.keyword.trim().length > 0) {
          primaryKeyword = inputObj.keyword.trim();
        }
        if (typeof inputObj.country === "string" && inputObj.country.trim().length > 0) {
          resolvedCountry = inputObj.country.trim().toLowerCase();
        }
      }

      const okPayload = unwrapOkTuple(body);
      if (okPayload !== null && typeof okPayload === "object") {
        if (url.includes("/v4/keKeywordOverview") && Array.isArray(okPayload) && okPayload[0] && typeof okPayload[0].keyword === "string") {
          foundAhrefsV4 = true;
          inspectedCount += 1;
          if (!primaryKeyword) primaryKeyword = okPayload[0].keyword.trim();
          continue;
        }
        if (url.includes("/v4/keGetSearchVolumeGoogle") || ("volume" in okPayload && "cpc_cents" in okPayload)) {
          foundAhrefsV4 = true;
          inspectedCount += 1;
          if (okPayload.volume !== undefined) primaryVolume = parseMetricInt(okPayload.volume);
          if (typeof okPayload.cpc_cents === "number" && Number.isFinite(okPayload.cpc_cents) && okPayload.cpc_cents >= 0) {
            primaryCpc = Math.round(okPayload.cpc_cents) / 100;
          }
          continue;
        }
        if (url.includes("/v4/keGetDifficulty") || (okPayload.difficulty && typeof okPayload.difficulty === "object" && "difficulty" in okPayload.difficulty)) {
          foundAhrefsV4 = true;
          inspectedCount += 1;
          const diffObj = okPayload.difficulty;
          if (diffObj && typeof diffObj === "object" && diffObj.difficulty !== undefined) {
            primaryDifficulty = parseMetricInt(diffObj.difficulty);
          }
          continue;
        }
        if (url.includes("/v4/keGetClicksGoogle") || ("clicks" in okPayload && "cps" in okPayload)) {
          foundAhrefsV4 = true;
          inspectedCount += 1;
          if (okPayload.clicks !== undefined && okPayload.clicks !== null) {
            primaryClicks = parseMetricInt(okPayload.clicks);
          }
          continue;
        }
        if (url.includes("/v4/keParentTopic") || (typeof okPayload.keyword === "string" && "link" in okPayload)) {
          foundAhrefsV4 = true;
          inspectedCount += 1;
          primaryParentTopic = normalizeParentTopic(okPayload.keyword);
          continue;
        }
        if (url.includes("/v4/keGetGlobalVolume") && Array.isArray(okPayload.volumePortionsByCountry)) {
          foundAhrefsV4 = true;
          inspectedCount += 1;
          if (primaryVolume === null) {
            const match = okPayload.volumePortionsByCountry.find(
              (c) => c && typeof c.country === "string" && c.country.toLowerCase() === resolvedCountry
            );
            if (match && match.volume !== undefined) {
              primaryVolume = parseMetricInt(match.volume);
            }
          }
          continue;
        }
        if (url.includes("/v4/keIdeasOverview") && Array.isArray(okPayload.ideas)) {
          foundAhrefsV4 = true;
          for (const idea of okPayload.ideas) {
            inspectedCount += 1;
            if (!idea || typeof idea !== "object") continue;
            const kw = String(idea.keyword || "").trim();
            if (!kw) continue;
            v4Ideas.push({
              keyword: kw,
              volume: parseMetricInt(idea.searches !== undefined ? idea.searches : idea.volume)
            });
          }
          continue;
        }
      }

      if (!Array.isArray(body)) {
        if (typeof body.country === "string" && body.country.trim().length > 0) {
          resolvedCountry = body.country.trim().toLowerCase();
        } else if (body.data && typeof body.data.country === "string" && body.data.country.trim().length > 0) {
          resolvedCountry = body.data.country.trim().toLowerCase();
        }
        const rows = findKeywordRows(body);
        if (!rows) continue;
        if (rows.length && !rows.some((row) => row && String(row.keyword || row.term || "").trim())) continue;
        foundContainer = true;
        for (const row of rows) {
          inspectedCount += 1;
          if (!row || typeof row !== "object") continue;
          const kw = String(row.keyword || row.term || "").trim();
          if (!kw) continue;
          const key = kw.toLowerCase();
          if (seen.has(key)) continue;
          seen.add(key);
          keywords.push({
            keyword: kw,
            volume: parseMetricInt(row.volume !== undefined ? row.volume : row.search_volume),
            difficulty: parseMetricInt(
              row.difficulty !== undefined
                ? row.difficulty
                : (row.kd !== undefined ? row.kd : row.keyword_difficulty)
            ),
            cpc: parseCurrencyNumber(row.cpc),
            clicks: parseMetricInt(row.clicks),
            parentTopic: normalizeParentTopic(
              row.parentTopic !== undefined ? row.parentTopic : row.parent_topic
            )
          });
        }
      }
    }

    if (foundAhrefsV4 && !foundContainer) {
      foundContainer = true;
      if (primaryKeyword) {
        seen.add(primaryKeyword.toLowerCase());
        keywords.push({
          keyword: primaryKeyword,
          volume: primaryVolume,
          difficulty: primaryDifficulty,
          cpc: primaryCpc,
          clicks: primaryClicks,
          parentTopic: primaryParentTopic
        });
      }
      for (const idea of v4Ideas) {
        const key = idea.keyword.toLowerCase();
        if (seen.has(key)) continue;
        seen.add(key);
        keywords.push({
          keyword: idea.keyword,
          volume: idea.volume,
          difficulty: null,
          cpc: null,
          clicks: null,
          parentTopic: null
        });
      }
    }

    if (!foundContainer) {
      return { ok: false, reason: "Missing Ahrefs keywords container in network payload." };
    }

    return {
      ok: true,
      inspectedCount,
      output: {
        country: resolvedCountry,
        keywords: keywords.slice(0, maxRows)
      }
    };
  }

  if (envelope.mode === "project_dom") {
    const dom = envelope.payload;
    if (!dom || typeof dom !== "object" || dom.containerFound === false) {
      return { ok: false, reason: "Missing Ahrefs keyword table or overview card in DOM payload." };
    }
    const headers = Array.isArray(dom.headers) ? dom.headers.map((h) => String(h || "").trim().toLowerCase()) : [];
    const idxKeyword = headers.findIndex((h) => h === "keyword" || h === "keywords" || h === "term");
    const resolvedCountry = typeof dom.country === "string" && dom.country.trim().length > 0
      ? dom.country.trim().toLowerCase()
      : defaultCountry;

    if (idxKeyword >= 0 && Array.isArray(dom.rows)) {
      const idxVolume = headers.findIndex((h) => h === "volume" || h === "sv" || h === "search volume");
      const idxDifficulty = headers.findIndex((h) => h === "kd" || h === "difficulty" || h === "keyword difficulty");
      const idxCpc = headers.findIndex((h) => h === "cpc");
      const idxClicks = headers.findIndex((h) => h === "clicks");
      const idxParent = headers.findIndex((h) => h === "parent topic" || h === "parent");

      const seen = new Set();
      const keywords = [];
      for (const cells of dom.rows) {
        if (!Array.isArray(cells)) continue;
        const kw = String(cells[idxKeyword] || "").trim();
        if (!kw) continue;
        const key = kw.toLowerCase();
        if (seen.has(key)) continue;
        seen.add(key);
        keywords.push({
          keyword: kw,
          volume: idxVolume >= 0 ? parseMetricInt(cells[idxVolume]) : null,
          difficulty: idxDifficulty >= 0 ? parseMetricInt(cells[idxDifficulty]) : null,
          cpc: idxCpc >= 0 ? parseCurrencyNumber(cells[idxCpc]) : null,
          clicks: idxClicks >= 0 ? parseMetricInt(cells[idxClicks]) : null,
          parentTopic: idxParent >= 0 ? normalizeParentTopic(cells[idxParent]) : null
        });
      }

      if (dom.rows.length && !keywords.length) {
        return { ok: false, reason: "Ahrefs returned unrecognized keyword rows." };
      }
      return {
        ok: true,
        inspectedCount: dom.rows.length,
        output: {
          country: resolvedCountry,
          keywords: keywords.slice(0, maxRows)
        }
      };
    }

    if (dom.overview && typeof dom.overview === "object" && typeof dom.overview.keyword === "string" && dom.overview.keyword.trim().length > 0) {
      const ov = dom.overview;
      return {
        ok: true,
        inspectedCount: 1,
        output: {
          country: resolvedCountry,
          keywords: [
            {
              keyword: ov.keyword.trim(),
              volume: parseMetricInt(ov.volume),
              difficulty: parseMetricInt(ov.difficulty),
              cpc: parseCurrencyNumber(ov.cpc),
              clicks: parseMetricInt(ov.clicks),
              parentTopic: normalizeParentTopic(ov.parentTopic)
            }
          ]
        }
      };
    }

    return { ok: false, reason: "Keyword column header or overview card not found in Ahrefs DOM." };
  }

  if (envelope.mode === "build_fetch") {
    return { ok: false, reason: "Warm fetch is disabled for ahrefs.keywords.overview@1." };
  }

  return { ok: false, reason: "Unsupported transform mode." };
}
