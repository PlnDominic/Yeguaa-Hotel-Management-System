export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { authorize, ADMIN_ROLES } from '@/server/auth';
import { sendApprovalEmail } from '@/server/emailService';
import { buildSetupLink } from '@/server/setupLink';

export async function POST(request) {
  const limited = limitRequest(request, 'approval-email', 20, 600000);
  if (limited) return limited;
  try {
    const auth = await authorize(request.headers.get('authorization'), ADMIN_ROLES);
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });

    // A password is never accepted here: the email carries a single-use set-password link instead.
    const { email, fullName, hotelName } = await request.json().catch(() => ({}));
    if (!email || !fullName) {
      return NextResponse.json({ success: false, error: 'Missing required fields: email, fullName' }, { status: 400 });
    }

    const setupLink = await buildSetupLink(email, request.headers.get('origin'));

    const result = await sendApprovalEmail({
      email, fullName, setupLink,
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
