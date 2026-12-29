'use client';
import React, { useCallback, useEffect, useRef, useState } from 'react';
import toast from 'react-hot-toast';
import { useUser } from '../context/UserContext';

// Signs the user out after a period with no mouse, keyboard, touch or scroll activity, in any open tab.
// Set NEXT_PUBLIC_IDLE_LOGOUT_MINUTES to change it (default 30; 0 turns it off).
const MINUTES = Number(process.env.NEXT_PUBLIC_IDLE_LOGOUT_MINUTES ?? 30);
const IDLE_MS = (Number.isFinite(MINUTES) ? MINUTES : 30) * 60 * 1000;
const WARN_MS = Math.min(60 * 1000, IDLE_MS / 2);   // the "still there?" countdown before sign-out
const KEY = 'yeguaa:lastActivity';
const EVENTS = ['mousemove', 'mousedown', 'keydown', 'touchstart', 'scroll', 'wheel', 'click'];

const readLast = () => Number(localStorage.getItem(KEY)) || Date.now();

export default function IdleLogout() {
  const { user, logoutUser } = useUser();
  const [secondsLeft, setSecondsLeft] = useState(null);
  const lastWrite = useRef(0);
  const signingOut = useRef(false);

  const touch = useCallback((force = false) => {
    const now = Date.now();
    if (!force && now - lastWrite.current < 3000) return;   // do not write storage on every mouse move
    lastWrite.current = now;
    try { localStorage.setItem(KEY, String(now)); } catch (e) { /* private mode: still works in this tab */ }
  }, []);

  useEffect(() => {
    if (!user || !IDLE_MS) return undefined;
    signingOut.current = false;
    touch(true);
    const onActivity = () => { if (!signingOut.current) { touch(); setSecondsLeft(null); } };
    EVENTS.forEach((e) => window.addEventListener(e, onActivity, { passive: true }));

    // Timestamps, not a timer countdown: a sleeping laptop or a background tab is signed out the moment it wakes.
    const tick = () => {
      if (signingOut.current) return;
      let idle;
      try { idle = Date.now() - readLast(); } catch (e) { idle = 0; }
      if (idle >= IDLE_MS) {
        signingOut.current = true;
        setSecondsLeft(null);
        logoutUser('/login').then(() => toast('You were signed out because of inactivity.', { icon: '🔒' }));
      } else if (idle >= IDLE_MS - WARN_MS) {
        setSecondsLeft(Math.ceil((IDLE_MS - idle) / 1000));
      } else {
        setSecondsLeft(null);
      }
    };
    const id = setInterval(tick, 1000);
    document.addEventListener('visibilitychange', tick);
    return () => {
      clearInterval(id);
      document.removeEventListener('visibilitychange', tick);
      EVENTS.forEach((e) => window.removeEventListener(e, onActivity));
    };
  }, [user, logoutUser, touch]);

  if (!user || secondsLeft === null) return null;
  return (
    <div role="alertdialog" aria-live="assertive" aria-label="Inactivity warning"
      style={{ position: 'fixed', inset: 0, zIndex: 10000, background: 'rgba(0,0,0,.6)', display: 'flex', alignItems: 'center', justifyContent: 'center', padding: 16 }}>
      <div style={{ background: '#1c1c1e', color: '#fff', borderRadius: 16, padding: 24, maxWidth: 360, width: '100%', textAlign: 'center' }}>
        <h2 style={{ fontSize: 18, fontWeight: 700, marginBottom: 8 }}>Still there?</h2>
        <p style={{ fontSize: 14, opacity: 0.8, marginBottom: 16 }}>
          For your security you will be signed out in <strong>{secondsLeft}</strong> second{secondsLeft === 1 ? '' : 's'} because there has been no activity.
        </p>
        <button type="button" onClick={() => { touch(true); setSecondsLeft(null); }}
          style={{ background: '#fa243c', color: '#fff', border: 0, borderRadius: 999, padding: '10px 20px', fontWeight: 600, cursor: 'pointer' }}>
          Stay signed in
        </button>
      </div>
    </div>
  );
}
