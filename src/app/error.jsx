'use client';
import { useEffect } from 'react';
import { reportError } from '@/lib/reportError';

export default function Error({ error, reset }) {
  useEffect(() => { reportError(error, 'boundary'); }, [error]);
  return (
    <div style={{ minHeight: '100dvh', display: 'grid', placeItems: 'center', padding: 24, textAlign: 'center', fontFamily: 'system-ui' }}>
      <div>
        <h1 style={{ fontSize: 22, fontWeight: 600, marginBottom: 8 }}>Something went wrong</h1>
        <p style={{ color: '#8E8E93', marginBottom: 16 }}>The error has been recorded. Please try again.</p>
        <button onClick={reset} style={{ background: '#FA243C', color: '#fff', border: 0, borderRadius: 10, padding: '10px 18px', fontWeight: 600 }}>Try again</button>
      </div>
    </div>
  );
}
