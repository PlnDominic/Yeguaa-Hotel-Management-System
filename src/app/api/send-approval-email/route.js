export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { authorize, ADMIN_ROLES } from '@/server/auth';
import { sendApprovalEmail } from '@/server/emailService';

export async function POST(request) {
  try {
    const auth = await authorize(request.headers.get('authorization'), ADMIN_ROLES);
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });

    const { email, fullName, password, hotelName } = await request.json().catch(() => ({}));
    if (!email || !fullName || !password) {
      return NextResponse.json({ success: false, error: 'Missing required fields: email, fullName, password' }, { status: 400 });
    }

    const result = await sendApprovalEmail({
      email, fullName, password,
      hotelName: hotelName || 'Yeguaa Hotel Management System',
    });

    if (result.skipped) {
      return NextResponse.json({ success: true, skipped: true, message: 'Email service not configured - email not sent' });
    }
    if (!result.success) {
      return NextResponse.json({ success: false, error: result.error || 'Failed to send email' }, { status: 500 });
    }
    return NextResponse.json({ success: true, message: 'Approval email sent successfully', messageId: result.messageId });
  } catch (error) {
    console.error('Error in send-approval-email endpoint:', error);
    return NextResponse.json({ success: false, error: error.message || 'Failed to send approval email' }, { status: 500 });
  }
}
