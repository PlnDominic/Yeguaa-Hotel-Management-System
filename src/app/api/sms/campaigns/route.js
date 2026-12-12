export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { handleCampaigns } from '@/server/smsHandlers';

export async function GET(request) {
  const limited = limitRequest(request, 'sms-read', 120, 60000);
  if (limited) return limited;
  try {
    const { status, body } = await handleCampaigns(request.headers.get('authorization'));
    return NextResponse.json(body, { status });
  } catch (error) {
    console.error('Error in /api/sms/campaigns:', error);
    return NextResponse.json({ success: false, error: 'Failed to load campaigns', data: [] }, { status: 500 });
  }
}
