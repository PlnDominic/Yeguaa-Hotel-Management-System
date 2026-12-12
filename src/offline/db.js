// Tiny promise wrapper over IndexedDB. Two stores:
//   reads: last good copy of Supabase GET responses, so pages open with the last synced data offline
//   queue: changes made offline, uploaded in order when the connection returns
const DB_NAME = 'yeguaa-hms-offline';
const DB_VERSION = 1;

let dbPromise;
const open = () => {
  if (typeof indexedDB === 'undefined') return Promise.reject(new Error('IndexedDB unavailable'));
  if (!dbPromise) {
    dbPromise = new Promise((resolve, reject) => {
      const req = indexedDB.open(DB_NAME, DB_VERSION);
      req.onupgradeneeded = () => {
        const db = req.result;
        if (!db.objectStoreNames.contains('reads')) {
          const s = db.createObjectStore('reads', { keyPath: 'key' });
          s.createIndex('t', 't');
        }
        if (!db.objectStoreNames.contains('queue')) db.createObjectStore('queue', { keyPath: 'id', autoIncrement: true });
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => { dbPromise = undefined; reject(req.error); };
    });
  }
  return dbPromise;
};

const run = async (store, mode, fn) => {
  const db = await open();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(store, mode);
    const result = fn(tx.objectStore(store));
    tx.oncomplete = () => resolve(result && 'result' in result ? result.result : undefined);
    tx.onerror = () => reject(tx.error);
    tx.onabort = () => reject(tx.error);
  });
};

export const dbGet = (store, key) => run(store, 'readonly', (s) => s.get(key));
export const dbPut = (store, value) => run(store, 'readwrite', (s) => s.put(value));
export const dbDelete = (store, key) => run(store, 'readwrite', (s) => s.delete(key));
export const dbClear = (store) => run(store, 'readwrite', (s) => s.clear());
export const dbAll = (store) => run(store, 'readonly', (s) => s.getAll());
export const dbCount = (store) => run(store, 'readonly', (s) => s.count());
export const dbKeys = (store) => run(store, 'readonly', (s) => s.getAllKeys());
