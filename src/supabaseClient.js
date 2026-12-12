import { createClient } from '@supabase/supabase-js';
import { configureOffline, persistRead, queueRestWrite, queueStorageUpload, readPersisted } from './offline';
import { READ_RPC } from './offline/config';

// Supabase URL and anon key come from NEXT_PUBLIC_* variables, which are inlined at BUILD time:
// after adding or changing them, redeploy.
const envUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
const envKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
const isProduction = process.env.NODE_ENV === 'production';

export const isSupabaseConfigured = Boolean(envUrl && envKey && envUrl.startsWith('http'));

// Local development falls back to the Supabase CLI defaults. Production never talks to localhost:
// an unconfigured build points at a reserved, unresolvable host and the app shows a setup screen.
const supabaseUrl = envUrl || (isProduction ? 'https://supabase-not-configured.invalid' : 'http://127.0.0.1:54321');
const supabaseAnonKey = envKey || 'anon-key-not-configured';

if (!isSupabaseConfigured) {
  console.error(
    'Supabase is not configured: set NEXT_PUBLIC_SUPABASE_URL and NEXT_PUBLIC_SUPABASE_ANON_KEY, then rebuild/redeploy.'
  );
}

// Custom fetch with retry logic
const fetchWithRetry = async (url, options, maxRetries = 3, timeout = 60000) => {
  let retries = 0;
  
  while (retries < maxRetries) {
    try {
      const controller = new AbortController();
      const timeoutId = setTimeout(() => controller.abort(), timeout);
      
      const response = await fetch(url, {
        ...options,
        signal: controller.signal
      });
      
      clearTimeout(timeoutId);
      
      // If the response is ok, return it
      if (response.ok) {
        return response;
      }
      
      // If we get a 5xx error, retry
      if (response.status >= 500) {
        console.warn(`Supabase request failed with status ${response.status}, retrying (${retries + 1}/${maxRetries})...`);
        retries++;
        // Wait before retrying (exponential backoff)
        await new Promise(resolve => setTimeout(resolve, 1000 * Math.pow(2, retries)));
        continue;
      }
      
      // For other errors, just return the response
      return response;
    } catch (error) {
      // If we get a network error or timeout, retry
      if (error.name === 'AbortError' || error.name === 'TypeError' || error.message.includes('network')) {
        console.warn(`Supabase request failed with error: ${error.message}, retrying (${retries + 1}/${maxRetries})...`);
        retries++;
        // Wait before retrying (exponential backoff)
        await new Promise(resolve => setTimeout(resolve, 1000 * Math.pow(2, retries)));
        continue;
      }
      
      // For other errors, throw
      throw error;
    }
  }
  
  // If we've exhausted all retries, throw an error
  throw new Error(`Failed after ${maxRetries} retries`);
};

// Enhanced logging for RLS-related errors
const logRLSError = (error, operation, tableName) => {
  if (error && error.code === '42501') {
    console.error(`RLS Policy Error: Permission denied when performing ${operation} on ${tableName}.`);
    console.error('This is likely due to Row Level Security policies preventing this operation.');
    console.error(`Error details: ${error.message}`);
    console.error(`Recommended fix: Check that the RLS policies for the ${tableName} table allow the current user to perform this operation.`);
    console.error('You may need to run the fix_user_profiles_rls.sql script to fix the policies.');
  } else if (error && error.details && error.details.includes('policy')) {
    console.error(`RLS Policy Error: ${error.message}`);
    console.error(`Error details: ${error.details}`);
    console.error('This is likely due to Row Level Security policies preventing this operation.');
  }
  return error;
};

// Create a custom Supabase client with error handling
// Fetch used for every Supabase request: logs permission errors and retries once after a 401
const baseFetch = (...args) => {
      // Extract request information for better error logging
      const url = args[0];
      const method = args[1]?.method || 'GET';
      let tableName = 'unknown';
      
      // Try to extract table name from URL
      try {
        const urlObj = new URL(url);
        const pathParts = urlObj.pathname.split('/');
        if (pathParts.includes('rest') && pathParts.includes('v1')) {
          const restIndex = pathParts.indexOf('rest');
          if (restIndex >= 0 && restIndex + 2 < pathParts.length) {
            tableName = pathParts[restIndex + 2];
          }
        }
      } catch (e) {
        // Ignore URL parsing errors
      }
      
      return fetch(...args).then(async response => {
        // Log auth errors
        if (response.status === 401 && String(url).includes('/rest/v1/')) {
          console.warn('Supabase authentication error: Unauthorized (401). Session may have expired or credentials may be invalid.');
          
          // Try to get current session and refresh token if needed
          const { data: sessionData } = await supabase.auth.getSession();
          if (sessionData?.session) {
            console.log('Session exists, attempting to refresh token...');
            const { data, error } = await supabase.auth.refreshSession();
            if (error) {
              console.error('Error refreshing session token:', error);
            } else if (data) {
              console.log('Successfully refreshed session token');
              // Retry the request with new token
              const newHeaders = new Headers(args[1]?.headers || {});
              newHeaders.set('Authorization', `Bearer ${data.session.access_token}`);
              
              const newOptions = {
                ...args[1],
                headers: newHeaders
              };
              
              // Return a new request with the updated token
              return fetch(args[0], newOptions);
            }
          } else {
            console.log('No session found, continuing as anonymous user');
          }
        }
        // Log permission errors in more detail
        if (response.status === 403) {
          console.warn(`Supabase permission error: Forbidden (403) when ${method} on ${tableName}. This may be due to Row Level Security policies.`);
          
          // Clone and read the response for error details
          const clonedResponse = response.clone();
          try {
            const errorData = await clonedResponse.json();
            if (errorData.error) {
              logRLSError(errorData, method, tableName);
            }
          } catch (e) {
            // Ignore JSON parsing errors
          }
        }
        
        return response;
      });
};

// ---- Instant page opens: stale-while-revalidate for REST reads ---------------------------------
// After a route change, the first reads are answered from the last response (when we have one)
// while a fresh copy is fetched in the background. Any write or RPC clears the cache, and reads
// outside the navigation window (realtime refetches, manual refresh) always go to the network.
const readCache = new Map();
const CACHE_MAX_AGE = 10 * 60 * 1000;
let staleOkUntil = 0;
let sessionCacheGeneration = 0;
export const clearSessionReadCache = () => {
  sessionCacheGeneration += 1;
  readCache.clear();
  staleOkUntil = 0;
};
export const markNavigation = () => { staleOkUntil = Date.now() + 1500; };

const cacheKey = (url, opts) => {
  const h = new Headers(opts?.headers || {});
  return [url, h.get('authorization'), h.get('accept'), h.get('prefer'), h.get('range')].join('|');
};

const replay = (hit) => new Response(hit.body, { status: hit.status, statusText: hit.statusText, headers: hit.headers });


// ---- Offline helpers ------------------------------------------------------------------------------
const isOffline = () => typeof navigator !== 'undefined' && navigator.onLine === false;
const offlineError = (message) => new Response(JSON.stringify({ message, code: 'OFFLINE', details: null, hint: null }), {
  status: 503, headers: { 'Content-Type': 'application/json', 'x-hms-offline': '1' },
});
const OFFLINE_WRITE_MESSAGE = "You're offline. This change needs a connection so it can be checked against the live records. Reconnect and try again.";

// Writes go straight to the server. With no connection, a short list of safe tables is saved on the device
// and uploaded later (see src/offline/config.js); everything else is refused with a clear message.
const writeThrough = async (args, url, method, opts) => {
  const headers = new Headers(opts?.headers || {});
  const tryQueue = async () => {
    const queued = await queueRestWrite(url, method, headers, opts?.body);
    return queued || null;
  };
  if (isOffline()) return (await tryQueue()) || offlineError(OFFLINE_WRITE_MESSAGE);
  try {
    return await baseFetch(...args);
  } catch (err) {
    if (err && err.name === 'AbortError') throw err;
    return (await tryQueue()) || offlineError(OFFLINE_WRITE_MESSAGE);
  }
};

const cachingFetch = async (...args) => {
  const [input, opts] = args;
  const url = typeof input === 'string' ? input : input?.url || String(input);
  const method = (opts?.method || (typeof input !== 'string' && input?.method) || 'GET').toUpperCase();
  const isRest = url.includes('/rest/v1/');
  if (!isRest && /\/storage\/v1\/object\//.test(url) && ['POST', 'PUT'].includes(method)) {
    const saveForLater = () => queueStorageUpload(url, method, new Headers(opts?.headers || {}), opts?.body);
    if (isOffline()) return (await saveForLater()) || offlineError(OFFLINE_WRITE_MESSAGE);
    try { return await baseFetch(...args); } catch (err) {
      if (err && err.name === 'AbortError') throw err;
      return (await saveForLater()) || offlineError(OFFLINE_WRITE_MESSAGE);
    }
  }
  if (!isRest) return baseFetch(...args);
  // Read-only server functions (reports, folios, queues): keep the last answer for each set of arguments for offline use.
  const rpcName = method === 'POST' ? /\/rest\/v1\/rpc\/([^/?]+)/.exec(url)?.[1] : null;
  if (rpcName && READ_RPC.test(rpcName)) {
    const savedUrl = `${url}#${typeof opts?.body === 'string' ? opts.body : ''}`;
    const rpcHeaders = new Headers(opts?.headers || {});
    const fromDevice = async () => (await readPersisted(savedUrl, rpcHeaders))
      || offlineError('Offline: this report has not been opened on this device yet. Open it once while online.');
    if (isOffline()) return fromDevice();
    try {
      const res = await baseFetch(...args);
      if (res.ok) persistRead(savedUrl, rpcHeaders, res);
      return res;
    } catch (err) {
      if (err && err.name === 'AbortError') throw err;
      return fromDevice();
    }
  }
  if (method !== 'GET') {
    // Older in-flight reads must not refill entries invalidated by a write.
    sessionCacheGeneration += 1;
    // A write drops every cached read of that table, including reads that embed it; an RPC could touch anything
    const m = /\/rest\/v1\/([^/?]+)/.exec(url);
    const table = m && m[1];
    if (!table || table === 'rpc') readCache.clear();
    else {
      for (const k of [...readCache.keys()]) {
        let d = k; try { d = decodeURIComponent(k); } catch (e) { /* keep raw */ }
        if (d.includes('/rest/v1/' + table + '?') || d.includes('/rest/v1/' + table + '|') || d.includes(table + '(') || d.includes(table + '!')) readCache.delete(k);
      }
    }
    return writeThrough(args, url, method, opts);
  }

  const key = cacheKey(url, opts);
  const hit = readCache.get(key);
  const cacheGeneration = sessionCacheGeneration;
  const reqHeaders = new Headers(opts?.headers || {});
  // No connection: answer from the copy kept on this device (or say plainly that there is none).
  if (isOffline()) return (await readPersisted(url, reqHeaders)) || offlineError('Offline: this page has no saved data on this device yet. Open it once while online.');
  const refresh = () => baseFetch(...args).then(async (res) => {
    if (res.ok) {
      const body = await res.clone().arrayBuffer();
      if (sessionCacheGeneration === cacheGeneration) {
        persistRead(url, reqHeaders, res);
        readCache.set(key, { body, status: res.status, statusText: res.statusText, headers: [...res.headers.entries()], t: Date.now() });
      }
    }
    return res;
  });
  if (hit && Date.now() - hit.t < CACHE_MAX_AGE && Date.now() < staleOkUntil) {
    refresh().catch(() => {});
    return replay(hit);
  }
  try {
    return await refresh();
  } catch (err) {
    // Flaky connection (browser says online but the request failed): fall back to the saved copy.
    const saved = await readPersisted(url, reqHeaders);
    if (saved) return saved;
    throw err;
  }
};

// Create a custom Supabase client with error handling
const supabase = createClient(supabaseUrl, supabaseAnonKey, {
  auth: {
    autoRefreshToken: true,
    persistSession: true,
    detectSessionInUrl: true
  },
  global: { fetch: cachingFetch }
});


configureOffline({
  getAccessToken: async () => (await supabase.auth.getSession()).data.session?.access_token || null,
  onSynced: () => {
    clearSessionReadCache();
    if (typeof window !== 'undefined') window.dispatchEvent(new Event('hms:synced'));
  },
});

// Add RLS error logging to specific methods without breaking the API
const originalFrom = supabase.from;
supabase.from = function(tableName) {
  const queryBuilder = originalFrom.call(this, tableName);
  
  // Save the original methods
  const originalInsert = queryBuilder.insert;
  const originalUpdate = queryBuilder.update;
  
  // Override insert method with logging
  queryBuilder.insert = function(data, options) {
    const result = originalInsert.call(this, data, options);
    
    // Add error logging to the promise chain
    const originalThen = result.then;
    result.then = function(onFulfilled, onRejected) {
      return originalThen.call(this, onFulfilled, 
        (error) => {
          if (error) {
            logRLSError(error, 'INSERT', tableName);
          }
          if (onRejected) return onRejected(error);
          return Promise.reject(error);
        }
      );
    };
    
    return result;
  };
  
  // Override update method with logging
  queryBuilder.update = function(data, options) {
    const result = originalUpdate.call(this, data, options);
    
    // Add error logging to the promise chain
    const originalThen = result.then;
    result.then = function(onFulfilled, onRejected) {
      return originalThen.call(this, onFulfilled, 
        (error) => {
          if (error) {
            logRLSError(error, 'UPDATE', tableName);
          }
          if (onRejected) return onRejected(error);
          return Promise.reject(error);
        }
      );
    };
    
    return result;
  };
  
  return queryBuilder;
};

// Log auth state changes for debugging
supabase.auth.onAuthStateChange((event, session) => {
  console.log(`Supabase auth state changed: ${event}`, session ? 'User is logged in' : 'No user logged in');
});

// Add a simple health check function to test connection
export const checkSupabaseConnection = async () => {
  try {
    // A simple query to check if Supabase is reachable
    const startTime = Date.now();
    const { data, error } = await supabase.from('health_check').select('*').limit(1);
    const endTime = Date.now();
    
    if (error && error.code !== 'PGRST116') {
      console.error('Supabase connection health check failed:', error);
      return { success: false, message: error.message, latency: endTime - startTime };
    }
    
    console.log(`Supabase connection health check successful. Latency: ${endTime - startTime}ms`);
    return { success: true, latency: endTime - startTime };
  } catch (err) {
    console.error('Supabase connection test failed with exception:', err);
    return { success: false, message: err.message };
  }
};

// Test access to a specific table
export const testTableAccess = async (tableName, operation = 'select') => {
  try {
    let result;
    const startTime = Date.now();
    
    switch (operation) {
      case 'select':
        result = await supabase.from(tableName).select('*').limit(1);
        break;
      case 'insert':
        // Create a test row with a unique ID that we can easily delete
        const testId = `test_${Date.now()}`;
        result = await supabase.from(tableName).insert({
          id: testId,
          test_field: 'This is a test entry',
          created_at: new Date().toISOString()
        });
        // If successful, delete the test row
        if (!result.error) {
          await supabase.from(tableName).delete().eq('id', testId);
        }
        break;
      case 'update':
        result = await supabase.from(tableName)
          .update({ updated_at: new Date().toISOString() })
          .eq('id', 'non_existent_id'); // Should fail softly if no rows match
        break;
      case 'delete':
        result = await supabase.from(tableName)
          .delete()
          .eq('id', 'non_existent_id'); // Should fail softly if no rows match
        break;
      default:
        return { success: false, message: `Unknown operation: ${operation}` };
    }
    
    const endTime = Date.now();
    
    if (result.error) {
      console.error(`Supabase ${operation} test on ${tableName} failed:`, result.error);
      return { 
        success: false, 
        message: result.error.message,
        code: result.error.code,
        details: result.error.details,
        operation,
        tableName,
        latency: endTime - startTime 
      };
    }
    
    console.log(`Supabase ${operation} test on ${tableName} successful. Latency: ${endTime - startTime}ms`);
    return { 
      success: true, 
      data: result.data, 
      operation,
      tableName,
      latency: endTime - startTime 
    };
  } catch (err) {
    console.error(`Supabase ${operation} test on ${tableName} failed with exception:`, err);
    return { success: false, message: err.message, operation, tableName };
  }
};

// Utility to diagnose RLS issues
export const diagnoseRLSIssues = async () => {
  const tables = ['rooms', 'reservations', 'users', 'health_check'];
  const operations = ['select', 'insert', 'update', 'delete'];
  const results = {};
  
  console.log('Starting Supabase RLS diagnosis...');
  console.log(`Auth status: ${supabase.auth.getSession() ? 'Authenticated' : 'Not authenticated'}`);
  
  for (const table of tables) {
    results[table] = {};
    for (const operation of operations) {
      console.log(`Testing ${operation} on ${table}...`);
      results[table][operation] = await testTableAccess(table, operation);
    }
  }
  
  console.log('RLS diagnosis complete:', results);
  return results;
};

// End-to-end tests (built with NEXT_PUBLIC_E2E=true) drive the data layer directly; compiled out otherwise
if (process.env.NEXT_PUBLIC_E2E === 'true') {
  window.__hmsSupabase = supabase;
}

// Log Supabase client initialization
console.log(`Supabase client initialized with URL: ${supabaseUrl}`);

/**
 * Lists all tables in the public schema
 */
export const listTables = async () => {
  // This function will be implemented as an RPC on the server
  // For now, we'll simulate it client-side by querying pg_tables
  try {
    const { data, error } = await supabase.rpc('list_tables');
    
    if (error) {
      // Fallback if RPC doesn't exist: query using PostgreSQL system catalog
      console.log('RPC list_tables not available, using fallback');
      const { data: fallbackData, error: fallbackError } = await supabase
        .from('_rpc')
        .select('*')
        .eq('name', 'list_tables')
        .limit(1);
      
      if (fallbackError || !fallbackData || fallbackData.length === 0) {
        console.error('Unable to list tables:', error);
        return [];
      }
    }
    
    return data || [];
  } catch (error) {
    console.error('Exception listing tables:', error);
    return [];
  }
};

/**
 * Checks if row-level security is enabled on a table
 * @param {string} tableName - The name of the table to check
 */
export const checkRLSEnabled = async (tableName) => {
  try {
    const { data, error } = await supabase.rpc('check_rls_enabled', { table_name: tableName });
    
    if (error) {
      console.error('Unable to check RLS:', error);
      return null;
    }
    
    return data;
  } catch (error) {
    console.error('Exception checking RLS:', error);
    return null;
  }
};

/**
 * Lists all policies for a specific table
 * @param {string} tableName - The name of the table to check
 */
export const listPolicies = async (tableName) => {
  try {
    const { data, error } = await supabase.rpc('list_policies', { table_name: tableName });
    
    if (error) {
      console.error('Unable to list policies:', error);
      return [];
    }
    
    return data || [];
  } catch (error) {
    console.error('Exception listing policies:', error);
    return [];
  }
};

/**
 * Executes a SQL query (admin only)
 * @param {string} query - The SQL query to execute
 */
export const runSQLQuery = async (query) => {
  try {
    const { data, error } = await supabase.rpc('run_sql_query', { query });
    
    if (error) {
      console.error('Unable to run SQL query:', error);
      return { success: false, error };
    }
    
    return { success: true, data };
  } catch (error) {
    console.error('Exception running SQL query:', error);
    return { success: false, error };
  }
};

export default supabase;
