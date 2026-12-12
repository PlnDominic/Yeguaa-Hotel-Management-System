export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { handleStatus } from '@/server/smsHandlers';

export async function GET(request) {
  const limited = limitRequest(request, 'sms-read', 120, 60000);
  if (limited) return limited;
  try {
    const query = Object.fromEntries(new URL(request.url).searchParams);
    const { status, body } = await handleStatus(request.headers.get('authorization'), query);
    return NextResponse.json(body, { status });
  } catch (error) {
    console.error('Error in /api/sms/status:', error);
    return NextResponse.json({ success: false, error: 'Failed to load SMS status' }, { status: 500 });
  }
}
