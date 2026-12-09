export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { createClient } from '@supabase/supabase-js';
import { authorize, MANAGER_ROLES } from '@/server/auth';
import { dispatchAlerts } from '@/server/alertDispatch';
import { sendSms } from '@/server/smsService';
import { sendAlertEmail } from '@/server/emailService';

const serviceClient = () => {
  const key = process.env.SUPABASE_SERVICE_KEY || process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY;
  const url = process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL;
  return key && url ? createClient(url, key) : null;
};

const run = async (request) => {
  const supabase = serviceClient();
  if (!supabase) {
    return NextResponse.json({ success: false, error: 'Alerts need SUPABASE_SERVICE_ROLE_KEY on the server' }, { status: 503 });
  }

  // Either the daily scheduled job (Bearer CRON_SECRET) or a signed-in manager pressing "Send alerts now".
  const header = request.headers.get('authorization') || '';
  const secret = process.env.CRON_SECRET;
  const isCron = Boolean(secret) && header === `Bearer ${secret}`;
  if (!isCron) {
    const auth = await authorize(header, MANAGER_ROLES);
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });
  }

  try {
    const result = await dispatchAlerts({ supabase, sendSms, sendAlertEmail, hotelName: process.env.HOTEL_NAME || 'Yeguaa Hotel' });
    return NextResponse.json({ success: true, ...result });
  } catch (error) {
    console.error('Alert dispatch failed:', error);
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
};

export const POST = run;
export const GET = run;   // Vercel Cron issues GET requests
