export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { authorize, ADMIN_ROLES } from '@/server/auth';
import { testEmailConfig, sendAlertEmail } from '@/server/emailService';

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

// Sends one fixed test message to an address an admin types in, so the mail login can be proven end to end.
export async function POST(request) {
  const limited = limitRequest(request, 'test-email', 5, 600000);
  if (limited) return limited;
  try {
    const auth = await authorize(request.headers.get('authorization'), ADMIN_ROLES);
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });
    const { to } = await request.json().catch(() => ({}));
    if (typeof to !== 'string' || !/^[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+$/.test(to.trim())) {
      return NextResponse.json({ success: false, error: 'Enter one valid email address' }, { status: 400 });
    }
    const result = await sendAlertEmail({
      to: to.trim(),
      subject: 'Test email from Yeguaa Hotel Management System',
      text: 'If you can read this, the hotel system can send email.',
    });
    if (result.skipped) return NextResponse.json({ success: false, error: 'Email is not set up on the server (EMAIL_USER / EMAIL_PASSWORD).' }, { status: 503 });
    if (!result.success) return NextResponse.json({ success: false, error: result.error || 'Sending failed' }, { status: 502 });
    return NextResponse.json({ success: true, message: `Test email sent to ${to.trim()}` });
  } catch (error) {
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
}
