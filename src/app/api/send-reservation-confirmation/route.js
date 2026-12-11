export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { authorize } from '@/server/auth';
import { sendReservationConfirmation } from '@/server/emailService';

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export async function POST(request) {
  const limited = limitRequest(request, 'reservation-email', 30, 600000);
  if (limited) return limited;
  try {
    const auth = await authorize(request.headers.get('authorization'));
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });

    const d = await request.json().catch(() => ({}));
    const email = String(d.email || '').trim();
    if (!EMAIL_RE.test(email) || email.length > 254) {
      return NextResponse.json({ success: false, error: 'A valid guest email is required' }, { status: 400 });
    }
    if (!d.guestName || !d.checkInDate || !d.checkOutDate) {
      return NextResponse.json({ success: false, error: 'Missing reservation details' }, { status: 400 });
    }

    if (d.kind && !['reservation', 'checked_in', 'checked_out'].includes(d.kind)) {
      return NextResponse.json({ success: false, error: 'Unknown email type' }, { status: 400 });
    }
    const result = await sendReservationConfirmation({ ...d, email });
    if (result.skipped) {
      return NextResponse.json({ success: true, skipped: true, message: 'Email service not configured - email not sent' });
    }
    if (!result.success) {
      console.error('Reservation confirmation email failed:', result.error);
      return NextResponse.json({ success: false, error: 'Could not send the confirmation email' }, { status: 500 });
    }
    return NextResponse.json({ success: true, message: 'Confirmation email sent' });
  } catch (error) {
    console.error('Error in send-reservation-confirmation:', error);
    return NextResponse.json({ success: false, error: 'Failed to send confirmation email' }, { status: 500 });
  }
}
