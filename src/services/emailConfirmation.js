import supabase from '../supabaseClient';
import { enqueueApi } from '../offline';

/** Ask the server to email the guest their booking confirmation. Never throws. */
export async function sendReservationConfirmationEmail(details) {
  const later = async () => { const q = await enqueueApi('/send-reservation-confirmation', JSON.stringify(details)); return { success: false, queued: q.queued, error: q.queued ? 'Offline: the confirmation email will be sent when the connection returns' : 'Offline' }; };
  if (typeof navigator !== 'undefined' && navigator.onLine === false) return later();
  try {
    const { data } = await supabase.auth.getSession();
    const base = process.env.NEXT_PUBLIC_API_URL || '/api';
    const res = await fetch(`${base}/send-reservation-confirmation`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data?.session?.access_token || ''}` },
      body: JSON.stringify(details),
    });
    const body = await res.json().catch(() => ({}));
    return { success: !!body.success, skipped: !!body.skipped, error: body.error, hint: body.hint };
  } catch (e) {
    if (e instanceof TypeError) return later();   // network failure
    return { success: false, error: e.message };
  }
}
