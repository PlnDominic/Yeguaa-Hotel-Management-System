export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { handleCreateUser } from '@/server/adminUserHandlers';

export async function POST(request) {
  try {
    const payload = await request.json().catch(() => ({}));
    const { status, body } = await handleCreateUser(request.headers.get('authorization'), payload);
    return NextResponse.json(body, { status });
  } catch (error) {
    console.error('Error in /api/admin/users/create:', error);
    return NextResponse.json({ success: false, error: 'Request failed' }, { status: 500 });
  }
}
