export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

import { NextResponse } from 'next/server';
import { limitRequest } from '@/server/rateLimit';
import { authorizePage, isManager } from '@/server/auth';

export async function GET(request, { params }) {
  const limited = limitRequest(request, 'rooms-get', 120, 60000);
  if (limited) return limited;
  try {
    const { id } = await params;
    const auth = await authorizePage(request.headers.get('authorization'), 'rooms', 'view');
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });

    const { data, error } = await auth.callerSupabase.from('rooms').select('*').eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) return NextResponse.json({ success: false, error: 'Room not found' }, { status: 404 });
    return NextResponse.json({ success: true, data });
  } catch (error) {
    console.error('Error fetching room:', error);
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
}

// Only whitelisted fields; pricing and room definition are manager-only (same rules as the original API).
const STAFF_FIELDS = ['status', 'guest', 'housekeeping_status'];
const MANAGER_FIELDS = ['price', 'type', 'capacity', 'amenities', 'room_number'];

export async function PUT(request, { params }) {
  const limited = limitRequest(request, 'rooms-put', 60, 60000);
  if (limited) return limited;
  try {
    const { id } = await params;
    const auth = await authorizePage(request.headers.get('authorization'), 'rooms', 'edit');
    if (auth.error) return NextResponse.json(auth.error.body, { status: auth.error.status });

    const payload = await request.json().catch(() => null);
    if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
      return NextResponse.json({ success: false, error: 'A room update must be a JSON object' }, { status: 400 });
    }
    const allowed = isManager(auth) ? [...STAFF_FIELDS, ...MANAGER_FIELDS] : STAFF_FIELDS;
    const rejected = Object.keys(payload).filter((k) => !allowed.includes(k) && !['id', 'created_at', 'updated_at'].includes(k));
    if (rejected.length) {
      return NextResponse.json({ success: false, error: `Not allowed to change: ${rejected.join(', ')}` }, { status: 403 });
    }
    const updateData = Object.fromEntries(Object.entries(payload).filter(([k]) => allowed.includes(k)));
    updateData.updated_at = new Date().toISOString();

    const { data, error } = await auth.callerSupabase.from('rooms').update(updateData).eq('id', id).select().maybeSingle();
    if (error?.code === '42501') {
      return NextResponse.json({ success: false, error: 'You do not have permission to update this room' }, { status: 403 });
    }
    if (error) throw error;
    if (!data) return NextResponse.json({ success: false, error: 'Room not found' }, { status: 404 });
    return NextResponse.json({ success: true, message: 'Room updated successfully', data });
  } catch (error) {
    console.error('Error updating room:', error);
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
}
