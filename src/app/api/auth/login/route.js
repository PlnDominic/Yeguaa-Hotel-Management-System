export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { handleLogin } from '@/server/loginHandler';

export async function POST(request) {
  try {
    const payload = await request.json().catch(() => ({}));
    const { status, body, headers } = await handleLogin(request.headers, payload);
    return NextResponse.json(body, { status, headers: { 'Cache-Control': 'no-store', ...(headers || {}) } });
  } catch (error) {
    console.error('Error in /api/auth/login:', error);
    return NextResponse.json({ success: false, error: 'Sign-in is temporarily unavailable. Try again shortly.' }, { status: 500 });
  }
}
