export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { authorizePage } from '@/server/auth';

export async function GET(request) {
  const limited = limitRequest(request, 'data-read', 120, 60000);
  if (limited) return limited;
  try {
    const auth = await authorizePage(request.headers.get('authorization'), 'rooms', 'view');
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });

    const q = new URL(request.url).searchParams;
    let query = auth.callerSupabase.from('rooms').select('*');
    if (q.get('status')) query = query.eq('status', q.get('status'));
    if (q.get('type')) query = query.eq('type', q.get('type'));
    if (q.get('min_price')) query = query.gte('price', parseFloat(q.get('min_price')));
    if (q.get('max_price')) query = query.lte('price', parseFloat(q.get('max_price')));

    const { data, error } = await query.order('room_number', { ascending: true });
    if (error) throw error;
    return NextResponse.json({ success: true, count: data.length, data });
  } catch (error) {
    console.error('Error fetching rooms:', error);
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
}
