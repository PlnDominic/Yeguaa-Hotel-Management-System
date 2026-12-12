// Offline mode: persistent read cache + a queue for a short list of safe writes + SMS queue.
// The Supabase client (src/supabaseClient.js) calls into this module; the UI reads status through
// useOfflineStatus. No other module imports the Supabase client from here, to keep the import graph acyclic.
import { optimisticRpc, rpcEffects } from './rpc';
import { applyQueued, fromTableCopy, tableOf } from './overlay';
import { dbAll, dbClear, dbCount, dbDelete, dbGet, dbKeys, dbPut } from './db';
import {
  API_BASE_URL, OFFLINE_STAMP_TABLES, rpcQueueable, tableQueueable, READ_CACHE_MAX_AGE_MS, READ_CACHE_MAX_BYTES,
  READ_CACHE_MAX_ENTRIES, SMS_MAX_AGE_MS,
} from './config';

const isBrowser = typeof window !== 'undefined';

// ---------------------------------------------------------------- state + subscriptions
const state = { queued: 0, needsAttention: 0, syncing: false, lastSyncAt: null, authRequired: false, updateAvailable: false };
const listeners = new Set();
const emit = () => listeners.forEach((l) => l({ ...state }));
export const subscribe = (fn) => { listeners.add(fn); return () => listeners.delete(fn); };
export const getSnapshot = () => ({ ...state });
export const setStatus = (patch) => { Object.assign(state, patch); emit(); };
export const getOfflineState = () => ({ queued: state.queued + state.needsAttention });

let providers = { getAccessToken: async () => null, getUserId: () => null, onSynced: () => {} };
export const configureOffline = (p) => { providers = { ...providers, ...p }; };

// ---------------------------------------------------------------- identity helpers
// supabase-js keeps the session in localStorage under sb-<ref>-auth-token. Reading it directly works offline,
// where getSession()/getUser() would try (and fail) to refresh an expired token over the network.
export const readStoredAuthUser = () => {
  if (!isBrowser) return null;
  try {
    for (let i = 0; i < localStorage.length; i += 1) {
      const k = localStorage.key(i);
      if (k && /^sb-.+-auth-token$/.test(k)) {
        const v = JSON.parse(localStorage.getItem(k));
        const u = v?.user || v?.currentSession?.user;
        if (u?.id) return u;
      }
    }
  } catch (e) { /* ignore */ }
  return null;
};
const currentUid = () => providers.getUserId() || readStoredAuthUser()?.id || null;

// ---------------------------------------------------------------- persistent read cache
const readKey = (uid, url, headers) => [uid, url, headers.get('accept') || '', headers.get('prefer') || '', headers.get('range') || ''].join('|');

let writesSincePrune = 0;
let readGeneration = 0;
const prune = async () => {
  try {
    const all = await dbAll('reads');
    const now = Date.now();
    const keep = all.filter((r) => now - r.t < READ_CACHE_MAX_AGE_MS).sort((a, b) => b.t - a.t);
    const drop = all.filter((r) => !keep.includes(r)).concat(keep.slice(READ_CACHE_MAX_ENTRIES));
    await Promise.all(drop.map((r) => dbDelete('reads', r.key)));
  } catch (e) { /* best effort */ }
};

export const persistRead = async (url, headers, response) => {
  const generation = readGeneration;
  const uid = currentUid();
  if (!uid || !isBrowser) return;
  try {
    const body = await response.clone().arrayBuffer();
    if (generation !== readGeneration || body.byteLength > READ_CACHE_MAX_BYTES) return;
    await dbPut('reads', {
      key: readKey(uid, url, headers), uid, url, body,
      status: response.status, headers: [...response.headers.entries()], t: Date.now(),
    });
    writesSincePrune += 1;
    if (writesSincePrune >= 50) { writesSincePrune = 0; prune(); }
  } catch (e) { /* storage full or blocked: offline reads just won't have this entry */ }
};

const selectOf = (url) => { try { return new URL(url, 'http://x').searchParams.get('select') || ''; } catch (e) { return ''; } };

// The saved copy of a read, with this device's queued changes applied. With no exact copy, the newest saved read of the
// same table stands in (filtered), so pages that were never opened with these exact filters still show data.
export const readPersisted = async (url, headers) => {
  const uid = currentUid();
  if (!uid) return null;
  try {
    let hit = await dbGet('reads', readKey(uid, url, headers));
    let fallback = false;
    const table = tableOf(url);
    if (!hit && table && /application\/json/.test(headers.get('accept') || 'application/json') && !/count=/.test(headers.get('prefer') || '')) {
      const want = selectOf(url);
      const same = (await dbAll('reads')).filter((r) => r.uid === uid && r.status === 200 && tableOf(r.url) === table
        && new Headers(r.headers).get('content-type')?.includes('json'))
        .sort((x, y) => (selectOf(y.url) === want) - (selectOf(x.url) === want) || y.t - x.t);
      if (same[0]) { hit = same[0]; fallback = true; }
    }
    if (!hit) return null;
    const h = new Headers(hit.headers);
    h.set('x-hms-offline', '1');
    const queued = table ? (await dbAll('queue')).filter((e) => e.uid === uid && e.kind === 'rest' && (e.table === table || (e.effects || []).some((f) => f.table === table))) : [];
    const wantsObject = /vnd\.pgrst\.object/.test(headers.get('accept') || '');
    const jsonBody = (h.get('content-type') || '').includes('json') && !/count=/.test(headers.get('prefer') || '');
    if (jsonBody && (queued.length || fallback)) {
      let rows = JSON.parse(new TextDecoder().decode(hit.body));
      if (Array.isArray(rows)) {
        rows = fallback ? fromTableCopy(rows, url) : rows;
        rows = applyQueued(rows, table, url, queued.sort((x, y) => x.id - y.id));
        h.delete('content-length'); h.delete('content-range');
        if (wantsObject) {
          if (rows.length !== 1) return new Response(JSON.stringify({ message: 'The result contains 0 rows', code: 'PGRST116' }), { status: 406, headers: h });
          return new Response(JSON.stringify(rows[0]), { status: hit.status, headers: h });
        }
        return new Response(JSON.stringify(rows), { status: hit.status, headers: h });
      }
    }
    return new Response(hit.body, { status: hit.status, headers: h });
  } catch (e) { return null; }
};

export const clearOfflineData = () => {
  readGeneration += 1;
  return dbClear('reads').catch(() => {});
};

// ---------------------------------------------------------------- write queue
export const isOfflineWritable = (table) => tableQueueable(table);

const uuid = () => (typeof crypto !== 'undefined' && crypto.randomUUID ? crypto.randomUUID()
  : 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => { const r = (Math.random() * 16) | 0; return (c === 'x' ? r : (r & 3) | 8).toString(16); }));

const refreshCounts = async () => {
  try {
    const uid = currentUid();
    const entries = (await dbAll('queue')).filter((e) => !uid || e.uid === uid);
    setStatus({
      queued: entries.filter((e) => e.state !== 'attention').length,
      needsAttention: entries.filter((e) => e.state === 'attention').length,
    });
  } catch (e) { /* IndexedDB unavailable */ }
};

const json = (status, body, extra = {}) => new Response(body === undefined ? null : JSON.stringify(body), {
  status, headers: { 'Content-Type': 'application/json', 'x-hms-offline': '1', ...extra },
});

// Queue a PostgREST write and answer as the server would, so the screen updates immediately.
// Returns a Response, or null when this write must not be made offline.
export const queueRestWrite = async (url, method, headers, rawBody) => {
  const m = /\/rest\/v1\/([^/?]+)(?:\/([^/?]+))?/.exec(url);
  const table = m && m[1];
  const rpcName = table === 'rpc' ? m[2] : null;
  const uid = currentUid();
  if (!table || !uid || !['POST', 'PATCH', 'DELETE'].includes(method)) return null;
  if (rpcName ? !rpcQueueable(rpcName) : !tableQueueable(table)) return null;
  const nowIso = new Date().toISOString();
  const keep = {};
  ['apikey', 'content-type', 'prefer', 'accept', 'accept-profile', 'content-profile'].forEach((h) => { if (headers.get(h)) keep[h] = headers.get(h); });

  let body = null;
  if (rawBody !== undefined && rawBody !== null) {
    try { body = typeof rawBody === 'string' ? JSON.parse(rawBody) : null; } catch (e) { return null; }
    if (method !== 'DELETE' && body === null) return null;
  }

  if (rpcName) {
    await dbPut('queue', {
      kind: 'rest', uid, url, method, table: 'rpc', rpc: rpcName, headers: keep, body: JSON.stringify(body || {}),
      effects: rpcEffects(rpcName, body || {}), createdAt: nowIso, state: 'pending', error: null,
    });
    await refreshCounts();
    return json(200, optimisticRpc(rpcName, body || {}, uuid));
  }

  const upsert = /[?&]on_conflict=/.test(url) || /resolution=/.test(headers.get('prefer') || '');
  // Give new rows their id now so the on-screen row and the uploaded row are the same record.
  let echo = body;
  if (method === 'POST') {
    const stamp = OFFLINE_STAMP_TABLES.includes(table);
    const rows = (Array.isArray(body) ? body : [body]).map((r) => ({ ...(stamp ? { created_at: nowIso } : {}), ...r, ...(upsert ? {} : { id: r.id || uuid() }) }));
    body = Array.isArray(body) ? rows : rows[0];
    echo = rows.map((r) => ({ created_at: nowIso, ...r }));
  }

  await dbPut('queue', {
    kind: 'rest', uid, url, method, table, headers: keep, body: body === null ? null : JSON.stringify(body),
    createdAt: nowIso, state: 'pending', error: null,
  });
  await refreshCounts();

  const wantsRows = /return=representation/.test(headers.get('prefer') || '');
  const single = /vnd\.pgrst\.object/.test(headers.get('accept') || '');
  if (method === 'POST') {
    if (!wantsRows) return new Response(null, { status: 201, headers: { 'x-hms-offline': '1' } });
    return json(201, single ? echo[0] : echo);
  }
  if (method === 'PATCH' && wantsRows) return json(200, single ? body : [body]);
  return new Response(null, { status: 204, headers: { 'x-hms-offline': '1' } });
};

// A photo or document upload (receipt, staff ID): the file is kept on the device and sent when the connection returns.
export const queueStorageUpload = async (url, method, headers, body) => {
  const uid = currentUid();
  if (!uid || !/\/storage\/v1\/object\//.test(url) || !['POST', 'PUT'].includes(method) || body == null) return null;
  try {
    const wrapped = new Response(body);   // turns FormData / Blob / text into bytes plus the right content-type
    const buf = await wrapped.arrayBuffer();
    if (buf.byteLength > 8 * 1024 * 1024) return null;
    const keep = {};
    ['apikey', 'x-upsert', 'cache-control'].forEach((h) => { if (headers.get(h)) keep[h] = headers.get(h); });
    keep['content-type'] = wrapped.headers.get('content-type') || headers.get('content-type') || 'application/octet-stream';
    await dbPut('queue', { kind: 'storage', uid, url, method, table: 'file', headers: keep, buf, createdAt: new Date().toISOString(), state: 'pending', error: null });
    await refreshCounts();
    const path = decodeURIComponent(url.split('/storage/v1/object/')[1] || '');
    return json(200, { Key: path, Id: uuid(), queued: true });
  } catch (e) { return null; }
};

// A call to one of this app's own server routes (e.g. the booking confirmation email), sent when the connection returns.
export const enqueueApi = async (path, bodyText) => {
  const uid = currentUid();
  if (!uid) return { queued: false };
  try {
    await dbPut('queue', { kind: 'api', uid, path, body: bodyText, table: 'message', createdAt: new Date().toISOString(), state: 'pending', error: null });
    await refreshCounts();
    return { queued: true };
  } catch (e) { return { queued: false }; }
};

// Units sold offline at one location that the server has not seen yet, per inventory item.
export const pendingSaleUnits = async (location) => {
  const uid = currentUid();
  const out = {};
  if (!uid) return out;
  try {
    (await dbAll('queue')).filter((e) => e.uid === uid && e.kind === 'rest' && e.table === 'inventory_transactions' && e.method === 'POST').forEach((e) => {
      const rows = JSON.parse(e.body || '[]');
      (Array.isArray(rows) ? rows : [rows]).forEach((r) => {
        if (r.transaction_type === 'sale' && r.department_name === location) out[r.item_id] = (out[r.item_id] || 0) + (Number(r.quantity) || 0);
      });
    });
  } catch (e) { /* ignore */ }
  return out;
};

export const enqueueSms = async (event, recordId, { source = 'reservation' } = {}) => {
  const uid = currentUid();
  if (!uid) return { queued: false };
  try {
    await dbPut('queue', { kind: 'sms', uid, event, recordId, source, createdAt: new Date().toISOString(), state: 'pending', error: null });
    await refreshCounts();
    return { queued: true };
  } catch (e) { return { queued: false }; }
};

export const listNeedsAttention = async () => {
  try {
    const uid = currentUid();
    return (await dbAll('queue')).filter((e) => e.state === 'attention' && (!uid || e.uid === uid));
  } catch (e) { return []; }
};

export const discardEntry = async (id) => { await dbDelete('queue', id); await refreshCounts(); };

export const retryEntry = async (id) => {
  const e = await dbGet('queue', id);
  if (e) await dbPut('queue', { ...e, state: 'pending', error: null });
  await refreshCounts();
  flushQueue();
};

// ---------------------------------------------------------------- upload
let flushing = false;

const errorText = async (res) => {
  try { const j = await res.clone().json(); return j.message || j.error || `HTTP ${res.status}`; } catch (e) { return `HTTP ${res.status}`; }
};

export const flushQueue = async () => {
  if (!isBrowser || flushing || navigator.onLine === false) return;
  flushing = true;   // claimed before any await, so two triggers at once (online + focus) cannot both upload
  const uid = currentUid();
  const entries = uid ? (await dbAll('queue').catch(() => [])).filter((e) => e.uid === uid && e.state !== 'attention') : [];
  if (entries.length === 0) { flushing = false; await refreshCounts(); return; }
  setStatus({ syncing: true });
  let uploaded = 0;
  try {
    for (const e of entries.sort((a, b) => a.id - b.id)) {
      const token = await providers.getAccessToken();
      if (!token) { setStatus({ authRequired: true }); break; }
      setStatus({ authRequired: false });

      if (e.kind === 'sms') {
        if (Date.now() - new Date(e.createdAt).getTime() > SMS_MAX_AGE_MS) { await dbDelete('queue', e.id); continue; }
        let res;
        try {
          res = await fetch(`${API_BASE_URL}/sms/send`, {
            method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
            body: JSON.stringify({ event: e.event, recordId: e.recordId, source: e.source }),
          });
        } catch (err) { break; } // still offline
        if (res.ok || res.status === 404) { await dbDelete('queue', e.id); uploaded += 1; continue; }
        if (res.status === 401) { setStatus({ authRequired: true }); break; }
        if (res.status >= 500) break;
        await dbPut('queue', { ...e, state: 'attention', error: await errorText(res) });
        continue;
      }

      if (e.kind === 'api' || e.kind === 'storage') {
        let r2;
        try {
          r2 = e.kind === 'api'
            ? await fetch(`${API_BASE_URL}${e.path}`, { method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }, body: e.body })
            : await fetch(e.url, { method: e.method, headers: { ...e.headers, Authorization: `Bearer ${token}` }, body: e.buf });
        } catch (err) { break; }
        if (r2.ok || r2.status === 404 || (e.kind === 'storage' && r2.status === 409)) { await dbDelete('queue', e.id); uploaded += 1; continue; }
        if (r2.status === 401) { setStatus({ authRequired: true }); break; }
        if (r2.status >= 500 || r2.status === 429) break;
        await dbPut('queue', { ...e, state: 'attention', error: await errorText(r2) });
        continue;
      }

      let res;
      try {
        res = await fetch(e.url, { method: e.method, headers: { ...e.headers, Authorization: `Bearer ${token}` }, body: e.body });
      } catch (err) { break; } // still offline
      // 409 on a POST: the row (same id) is already on the server from an earlier, interrupted upload.
      if (res.ok || (e.method === 'POST' && res.status === 409 && e.table !== 'rpc')) { await dbDelete('queue', e.id); uploaded += 1; continue; }
      if (res.status === 401) { setStatus({ authRequired: true }); break; }
      if (res.status >= 500 || res.status === 429) break;
      await dbPut('queue', { ...e, state: 'attention', error: await errorText(res) });
    }
  } finally {
    flushing = false;
    await refreshCounts();
    setStatus({ syncing: false, ...(uploaded > 0 ? { lastSyncAt: Date.now() } : {}) });
    if (uploaded > 0) providers.onSynced();
  }
};

// ---------------------------------------------------------------- start-up
let started = false;
export const startOffline = () => {
  if (!isBrowser || started) return;
  started = true;
  refreshCounts();
  const kick = () => { flushQueue(); };
  window.addEventListener('online', kick);
  window.addEventListener('focus', kick);
  setInterval(() => { if (navigator.onLine !== false) flushQueue(); }, 30000);
  kick();
};
export { dbCount, dbKeys };
