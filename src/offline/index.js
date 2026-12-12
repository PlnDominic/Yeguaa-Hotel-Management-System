// Offline mode: persistent read cache + a queue for a short list of safe writes + SMS queue.
// The Supabase client (src/supabaseClient.js) calls into this module; the UI reads status through
// useOfflineStatus. No other module imports the Supabase client from here, to keep the import graph acyclic.
import { dbAll, dbClear, dbCount, dbDelete, dbGet, dbKeys, dbPut } from './db';
import {
  API_BASE_URL, OFFLINE_WRITE_TABLES, READ_CACHE_MAX_AGE_MS, READ_CACHE_MAX_BYTES,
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

export const readPersisted = async (url, headers) => {
  const uid = currentUid();
  if (!uid) return null;
  try {
    const hit = await dbGet('reads', readKey(uid, url, headers));
    if (!hit) return null;
    const h = new Headers(hit.headers);
    h.set('x-hms-offline', '1');
    return new Response(hit.body, { status: hit.status, headers: h });
  } catch (e) { return null; }
};

export const clearOfflineData = () => {
  readGeneration += 1;
  return dbClear('reads').catch(() => {});
};

// ---------------------------------------------------------------- write queue
export const isOfflineWritable = (table) => OFFLINE_WRITE_TABLES.includes(table);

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
  const m = /\/rest\/v1\/([^/?]+)/.exec(url);
  const table = m && m[1];
  const uid = currentUid();
  if (!table || !uid || !isOfflineWritable(table) || !['POST', 'PATCH', 'DELETE'].includes(method)) return null;
  if (/[?&]on_conflict=/.test(url) || /resolution=/.test(headers.get('prefer') || '')) return null; // upserts need the server

  let body = null;
  if (rawBody !== undefined && rawBody !== null) {
    try { body = typeof rawBody === 'string' ? JSON.parse(rawBody) : null; } catch (e) { return null; }
    if (method !== 'DELETE' && body === null) return null;
  }
  // Give new rows their id now so the on-screen row and the uploaded row are the same record.
  const nowIso = new Date().toISOString();
  let echo = body;
  if (method === 'POST') {
    const rows = (Array.isArray(body) ? body : [body]).map((r) => ({ ...r, id: r.id || uuid() }));
    body = Array.isArray(body) ? rows : rows[0];
    echo = rows.map((r) => ({ created_at: nowIso, ...r }));
  }

  const keep = {};
  ['apikey', 'content-type', 'prefer', 'accept', 'accept-profile', 'content-profile'].forEach((h) => { if (headers.get(h)) keep[h] = headers.get(h); });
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
  const uid = currentUid();
  if (!uid) return;
  const entries = (await dbAll('queue').catch(() => [])).filter((e) => e.uid === uid && e.state !== 'attention');
  if (entries.length === 0) { await refreshCounts(); return; }
  flushing = true;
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

      let res;
      try {
        res = await fetch(e.url, { method: e.method, headers: { ...e.headers, Authorization: `Bearer ${token}` }, body: e.body });
      } catch (err) { break; } // still offline
      // 409 on a POST: the row (same id) is already on the server from an earlier, interrupted upload.
      if (res.ok || (e.method === 'POST' && res.status === 409)) { await dbDelete('queue', e.id); uploaded += 1; continue; }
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
