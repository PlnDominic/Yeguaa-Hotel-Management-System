export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { handleSend } from '@/server/smsHandlers';

export async function POST(request) {
  try {
    const payload = await request.json().catch(() => ({}));
    const { status, body } = await handleSend(request.headers.get('authorization'), payload);
    return NextResponse.json(body, { status });
  } catch (error) {
    console.error('Error in /api/sms/send:', error);
    return NextResponse.json({ success: false, error: 'Failed to send SMS' }, { status: 500 });
  }
}
