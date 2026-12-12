// Pure helpers: show rows the way the server would, once the changes queued on this device are applied.
// Used when a read is answered from the device copy, so a sale or booking made offline appears straight away.
const RESERVED = new Set(['select', 'order', 'limit', 'offset', 'or', 'and', 'not', 'columns']);

const parseQuery = (url) => {
  const i = url.indexOf('?');
  const out = [];
  if (i < 0) return out;
  new URLSearchParams(url.slice(i + 1)).forEach((v, k) => out.push([k, v]));
  return out;
};

/** The simple column=eq.value filters of a PostgREST URL (everything else is left to the server). */
const eqFilters = (url) => parseQuery(url)
  .filter(([k, v]) => !RESERVED.has(k) && v.startsWith('eq.'))
  .map(([k, v]) => [k, v.slice(3)]);

const matches = (row, filters) => filters.every(([k, v]) => row[k] !== undefined && row[k] !== null && String(row[k]) === v);

const sortRows = (rows, url) => {
  const order = parseQuery(url).find(([k]) => k === 'order');
  if (!order) return rows;
  const keys = order[1].split(',').map((p) => { const [col, dir = 'asc'] = p.split('.'); return [col, dir === 'desc' ? -1 : 1]; });
  return [...rows].sort((a, b) => {
    for (const [col, dir] of keys) {
      const x = a[col]; const y = b[col];
      if (x === y) continue;
      if (x === undefined || x === null) return 1;
      if (y === undefined || y === null) return -1;
      return (x > y ? 1 : -1) * dir;
    }
    return 0;
  });
};

/**
 * rows: the saved copy of a read; url: the read being answered; entries: queued REST writes (oldest first).
 * Returns the rows with those writes applied. Only top-level columns are touched; embedded relations are left as saved.
 */
function applyQueued(rows, table, url, entries) {
  const filters = eqFilters(url);
  let out = Array.isArray(rows) ? rows.map((r) => ({ ...r })) : [];
  let changed = false;
  for (const e of entries) {
    if (e.kind !== 'rest') continue;
    for (const fx of (e.effects || [])) {
      if (fx.table !== table) continue;
      if (fx.insert) { out.push({ created_at: e.createdAt, ...fx.insert }); changed = true; continue; }
      out = out.map((r) => (matches(r, fx.match) ? (changed = true, { ...r, ...fx.set }) : r));
    }
    if (e.table !== table) continue;
    let body = null;
    try { body = e.body ? JSON.parse(e.body) : null; } catch (err) { continue; }
    const target = eqFilters(e.url);
    if (e.method === 'POST') {
      for (const r of (Array.isArray(body) ? body : [body])) {
        if (!r || out.some((x) => x.id !== undefined && x.id === r.id)) continue;
        out.push({ created_at: e.createdAt, ...r });
        changed = true;
      }
    } else if (e.method === 'PATCH' && body && target.length) {
      out = out.map((r) => (matches(r, target) ? (changed = true, { ...r, ...body }) : r));
    } else if (e.method === 'DELETE' && target.length) {
      const before = out.length;
      out = out.filter((r) => !matches(r, target));
      if (out.length !== before) changed = true;
    }
  }
  if (!changed) return rows;
  out = out.filter((r) => matches(r, filters));
  out = sortRows(out, url);
  const limit = parseQuery(url).find(([k]) => k === 'limit');
  if (limit && Number(limit[1]) > 0) out = out.slice(0, Number(limit[1]));
  return out;
}

/** A read with no exact saved copy: reuse the newest saved read of the same table and filter it. */
function fromTableCopy(rows, url) {
  const filters = eqFilters(url);
  let out = Array.isArray(rows) ? rows.filter((r) => matches(r, filters)) : [];
  out = sortRows(out, url);
  const limit = parseQuery(url).find(([k]) => k === 'limit');
  if (limit && Number(limit[1]) > 0) out = out.slice(0, Number(limit[1]));
  return out;
}

const tableOf = (url) => { const m = /\/rest\/v1\/([^/?]+)/.exec(url); return m && m[1] !== 'rpc' ? m[1] : null; };

module.exports = { applyQueued, fromTableCopy, eqFilters, tableOf };
