export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';
export const maxDuration = 60;

import { NextResponse } from 'next/server';
import { createClient } from '@supabase/supabase-js';
import { timingSafeEqual } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { format } from 'date-fns';
import { jsPDF } from 'jspdf';
import { authorize, serviceKeyFromEnv, MANAGER_ROLES } from '@/server/auth';
import { sendReportEmail, reportRecipientsFromEnv } from '@/server/emailService';
import { fetchBoardData, coverPage, renderBoardSections, addFooters } from '@/utils/boardPdf';
import { HOTEL_NAME } from '@/lib/hotelBrand';

const sameSecret = (a, b) => a.length === b.length && timingSafeEqual(Buffer.from(a), Buffer.from(b));

// The calendar month before `now`, in UTC (the hotel is on GMT, so this is also Accra time).
const previousMonth = (now = new Date()) => {
  const start = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 1, 1, 0, 0, 0, 0));
  const end = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), 0, 23, 59, 59, 999));
  return { start, end };
};

const run = async (request) => {
  const key = serviceKeyFromEnv();
  const url = process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL;
  if (!key || !url) {
    return NextResponse.json({ success: false, error: 'The monthly report needs SUPABASE_SERVICE_ROLE_KEY on the server' }, { status: 503 });
  }

  // Either the monthly scheduled job (Bearer CRON_SECRET) or a signed-in manager asking for it now.
  const header = request.headers.get('authorization') || '';
  const secret = process.env.CRON_SECRET;
  const isCron = Boolean(secret) && sameSecret(header, `Bearer ${secret}`);
  let preparedBy = 'Automated monthly report';
  if (!isCron) {
    const auth = await authorize(header, MANAGER_ROLES);
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });
    preparedBy = auth.user?.email ? `Requested by ${auth.user.email}` : 'Management';
  }

  const recipients = reportRecipientsFromEnv();
  if (!recipients.length) {
    return NextResponse.json({ success: false, error: 'No owner/director emails are configured (set REPORT_RECIPIENTS)' }, { status: 400 });
  }

  try {
    const supabase = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
    const { start, end } = previousMonth();
    const data = await fetchBoardData(supabase, start, end);

    const doc = new jsPDF();
    let logo = null;
    try {
      const buf = await readFile(path.join(process.cwd(), 'public', 'logo.jpg'));
      logo = `data:image/jpeg;base64,${buf.toString('base64')}`;
    } catch { /* the logo is optional */ }
    coverPage(doc, logo, `${format(start, 'd MMMM yyyy')} - ${format(end, 'd MMMM yyyy')}`, preparedBy);
    renderBoardSections(doc, 20, data);
    addFooters(doc);

    const monthName = format(start, 'MMMM yyyy');
    const filename = `${HOTEL_NAME.replace(/\s+/g, '_')}_Board_Report_${format(start, 'yyyy-MM')}.pdf`;
    const result = await sendReportEmail({
      to: recipients,
      reportName: `Board report for ${monthName}`,
      filename,
      pdfBase64: Buffer.from(doc.output('arraybuffer')).toString('base64'),
      note: `The monthly board report for ${monthName} is attached. It was generated automatically from the live records.`,
    });
    if (result.skipped) return NextResponse.json({ success: false, error: 'Email service is not configured on the server' }, { status: 503 });
    if (!result.success) return NextResponse.json({ success: false, error: result.error || 'Failed to send email' }, { status: 500 });
    return NextResponse.json({ success: true, month: monthName, sent: recipients.length });
  } catch (error) {
    console.error('Monthly board report failed:', error);
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
};

export const POST = run;
export const GET = run;   // Vercel Cron issues GET requests
