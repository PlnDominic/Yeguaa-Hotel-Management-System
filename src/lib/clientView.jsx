'use client';
import React, { useEffect, useState } from 'react';

// Client-only page loader, used instead of next/dynamic(..., { ssr: false }).
// next/dynamic suspends even when the chunk is already loaded, and React then holds the finished page back for
// ~300ms after showing the empty fallback (the blank flash after every first click). This loader starts the
// import as soon as the route code runs and draws the page on the very first render once it is in memory.
let hydrated = false; // the first render of a hard page load must match the server's empty HTML

export function clientView(loader) {
  let mod = null;
  let pending = null;
  const load = () => pending || (pending = loader().then((m) => { mod = m.default || m; return mod; }));
  if (typeof window !== 'undefined') load().catch(() => {});

  return function ClientView(props) {
    const [View, setView] = useState(() => (hydrated ? mod : null));
    useEffect(() => {
      hydrated = true;
      if (View) return undefined;
      let alive = true;
      load().then((m) => { if (alive) setView(() => m); });
      return () => { alive = false; };
    }, [View]);
    return View ? <View {...props} /> : null;
  };
}
