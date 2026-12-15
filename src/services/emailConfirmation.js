import supabase from '../supabaseClient';
import { enqueueApi } from '../offline';

/** Why a send failed, in words for staff: the server's hint, or its error, or a sign-in message for a 401. */
export const emailFailureText = (result) => {
  if (result?.status === 401) return 'Your session has expired: sign in again, then resend from the guest record.';
  return result?.hint || result?.error || 'unknown reason';
};

/** Ask the server to email the guest their booking confirmation. Never throws. */
export async function sendReservationConfirmationEmail(details) {
  const later = async () => { const q = await enqueueApi('/send-reservation-confirmation', JSON.stringify(details)); return { success: false, queued: q.queued, error: q.queued ? 'Offline: the confirmation email will be sent when the connection returns' : 'Offline' }; };
  if (typeof navigator !== 'undefined' && navigator.onLine === false) return later();
  try {
    const base = process.env.NEXT_PUBLIC_API_URL || '/api';
    const post = async (token) => fetch(`${base}/send-reservation-confirmation`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token || ''}` },
      body: JSON.stringify(details),
    });
    const { data } = await supabase.auth.getSession();
    let res = await post(data?.session?.access_token);
    if (res.status === 401) {
      // The token may have just expired: get a fresh one and try once more.
      const { data: fresh } = await supabase.auth.refreshSession();
      if (fresh?.session?.access_token) res = await post(fresh.session.access_token);
    }
    const body = await res.json().catch(() => ({}));
    const error = body.error || (res.ok ? undefined : `The server answered ${res.status}`);
    return { success: !!body.success, skipped: !!body.skipped, error, hint: body.hint, status: res.status };
  } catch (e) {
    if (e instanceof TypeError) return later();   // network failure
    return { success: false, error: e.message };
  }
}
