export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { handleBulkSend } from '@/server/smsHandlers';

export async function POST(request) {
  const limited = limitRequest(request, 'sms-bulk', 5, 600000);
  if (limited) return limited;
  try {
    const payload = await request.json().catch(() => ({}));
    const { status, body } = await handleBulkSend(request.headers.get('authorization'), payload);
    return NextResponse.json(body, { status });
  } catch (error) {
    console.error('Error in /api/sms/bulk:', error);
    return NextResponse.json({ success: false, error: 'Failed to send bulk messages' }, { status: 500 });
  }
}
