export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { authorize } from '@/server/auth';

export async function GET(request) {
  const limited = limitRequest(request, 'data-read', 120, 60000);
  if (limited) return limited;
  try {
    const auth = await authorize(request.headers.get('authorization'));
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });

    const q = new URL(request.url).searchParams;
    let query = auth.supabase.from('reservations').select('*');
    if (q.get('status')) query = query.eq('status', q.get('status'));
    if (q.get('room_id')) query = query.eq('room_id', q.get('room_id'));

    const { data, error } = await query.order('check_in_date', { ascending: false });
    if (error) throw error;
    return NextResponse.json({ success: true, count: data.length, data });
  } catch (error) {
    console.error('Error fetching reservations:', error);
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
}
