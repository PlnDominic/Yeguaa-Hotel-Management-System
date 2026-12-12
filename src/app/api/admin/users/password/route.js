export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { handleSetPassword } from '@/server/adminUserHandlers';

export async function POST(request) {
  const limited = limitRequest(request, 'admin-users', 20, 60000);
  if (limited) return limited;
  try {
    const payload = await request.json().catch(() => ({}));
    const { status, body } = await handleSetPassword(request.headers.get('authorization'), payload);
    return NextResponse.json(body, { status });
  } catch (error) {
    console.error('Error in /api/admin/users/password:', error);
    return NextResponse.json({ success: false, error: 'Request failed' }, { status: 500 });
  }
}
