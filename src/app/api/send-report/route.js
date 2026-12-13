export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { authorize, MANAGER_ROLES } from '@/server/auth';
import { sendReportEmail, reportRecipientsFromEnv } from '@/server/emailService';

const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const MAX_PDF_BASE64 = 14 * 1024 * 1024; // ~10 MB of PDF

// How many owner/director addresses are configured (the addresses themselves are not exposed).
export async function GET(request) {
  const auth = await authorize(request.headers.get('authorization'), MANAGER_ROLES);
  if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });
  return NextResponse.json({ success: true, directors: reportRecipientsFromEnv().length });
}

export async function POST(request) {
  const limited = limitRequest(request, 'send-report', 20, 600000);
  if (limited) return limited;
  try {
    const auth = await authorize(request.headers.get('authorization'), MANAGER_ROLES);
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });

    const body = await request.json().catch(() => ({}));
    const extra = (Array.isArray(body.to) ? body.to : []).map((e) => String(e).trim()).filter(Boolean);
    if (extra.some((e) => !EMAIL.test(e))) return NextResponse.json({ success: false, error: 'One of the email addresses is not valid' }, { status: 400 });

    const recipients = [...new Set([...(body.includeDirectors ? reportRecipientsFromEnv() : []), ...extra])];
    if (!recipients.length) {
      return NextResponse.json({ success: false, error: body.includeDirectors ? 'No owner/director emails are configured (set REPORT_RECIPIENTS on the server)' : 'Add at least one recipient' }, { status: 400 });
    }
    if (recipients.length > 20) return NextResponse.json({ success: false, error: 'At most 20 recipients' }, { status: 400 });

    const pdfBase64 = String(body.pdfBase64 || '').replace(/^data:application\/pdf[^,]*;base64,/, '');
    if (!pdfBase64) return NextResponse.json({ success: false, error: 'The report file is missing' }, { status: 400 });
    if (pdfBase64.length > MAX_PDF_BASE64) return NextResponse.json({ success: false, error: 'The report is too large to email' }, { status: 413 });

    const result = await sendReportEmail({
      to: recipients,
      reportName: String(body.reportName || 'Report').slice(0, 120),
      filename: String(body.filename || 'report.pdf').replace(/[^\w.\- ]/g, '_').slice(0, 120),
      pdfBase64,
      note: String(body.note || '').slice(0, 1000),
      sentBy: auth.user?.email || undefined,
    });
    if (result.skipped) return NextResponse.json({ success: false, error: 'Email service is not configured on the server' }, { status: 503 });
    if (!result.success) return NextResponse.json({ success: false, error: result.error || 'Failed to send email' }, { status: 500 });
    return NextResponse.json({ success: true, sent: recipients.length });
  } catch (error) {
    console.error('Error in send-report endpoint:', error);
    return NextResponse.json({ success: false, error: 'Failed to send the report' }, { status: 500 });
  }
}
