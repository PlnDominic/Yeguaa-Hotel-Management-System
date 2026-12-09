export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { authorize, ADMIN_ROLES } from '@/server/auth';
import { testEmailConfig } from '@/server/emailService';

export async function GET(request) {
  try {
    const auth = await authorize(request.headers.get('authorization'), ADMIN_ROLES);
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });
    const configured = await testEmailConfig();
    return NextResponse.json({
      success: true,
      configured,
      message: configured
        ? 'Email service is properly configured'
        : 'Email service not configured. Set EMAIL_USER and EMAIL_PASSWORD in .env.local',
    });
  } catch (error) {
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
}
