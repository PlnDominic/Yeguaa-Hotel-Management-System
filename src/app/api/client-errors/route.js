export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';

const clip = (v, n) => String(v ?? '').slice(0, n);

// Receives browser errors and writes one structured line per error to the server log (Vercel > Logs).
export async function POST(request) {
  const limited = limitRequest(request, 'client-errors', 20, 60000);
  if (limited) return limited;
  try {
    const b = await request.json();
    console.error('[client-error]', JSON.stringify({
      message: clip(b.message, 500),
      stack: clip(b.stack, 2000),
      url: clip(b.url, 300),
      source: clip(b.source, 40),
      ua: clip(request.headers.get('user-agent'), 200),
      at: new Date().toISOString(),
    }));
  } catch { /* ignore malformed reports */ }
  return new NextResponse(null, { status: 204 });
}
