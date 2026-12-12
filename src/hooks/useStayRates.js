import { useCallback, useEffect, useState } from 'react';
import supabase from '../supabaseClient';

const FALLBACK_TYPES = [{ code: 'overnight', name: 'Overnight', kind: 'nightly', max_hours: null, min_nights: 1, is_active: true }];

/**
 * Stay types and the room rate card. `quote(room, stayType, nights)` previews what the server will charge
 * (the server stamps the saved price itself). Before the rate card exists in the database it falls back to the room's list price.
 */
const useStayRates = () => {
  const [stayTypes, setStayTypes] = useState(FALLBACK_TYPES);
  const [rates, setRates] = useState({});
  const [loaded, setLoaded] = useState(false);

  const load = useCallback(async () => {
    const [t, r] = await Promise.all([
      supabase.from('stay_types').select('*').order('sort_order'),
      supabase.from('room_rates').select('room_type, stay_type, rate'),
    ]);
    if (!t.error && t.data?.length) setStayTypes(t.data);
    if (!r.error && r.data) {
      const next = {};
      r.data.forEach((row) => { (next[row.room_type] = next[row.room_type] || {})[row.stay_type] = Number(row.rate); });
      setRates(next);
    }
    setLoaded(true);
  }, []);

  useEffect(() => { load(); }, [load]);

  const rateFor = useCallback((room, code = 'overnight') => {
    if (!room) return null;
    const card = rates[room.type]?.[code];
    if (card > 0) return card;
    if (code === 'overnight') { const p = Number(room.price); return p > 0 ? p : null; }
    return null;
  }, [rates]);

  const quote = useCallback((room, code = 'overnight', nights = 1) => {
    const st = stayTypes.find((s) => s.code === code) || FALLBACK_TYPES[0];
    const rate = rateFor(room, code);
    const n = st.kind === 'flat' ? 1 : Math.max(1, nights);
    const short = st.kind === 'nightly' && st.min_nights > n;
    const billed = short ? rateFor(room, 'overnight') : rate;
    return { stayType: st, rate: billed, nights: n, total: billed ? billed * n : 0,
      note: short ? `Minimum ${st.min_nights} nights for ${st.name.toLowerCase()}; fewer nights are charged at the overnight rate.`
        : st.kind === 'flat' ? `One flat charge for up to ${st.max_hours} hours; longer stays are charged by the night.` : null };
  }, [stayTypes, rateFor]);

  return { stayTypes: stayTypes.filter((s) => s.is_active !== false), allStayTypes: stayTypes, rates, loaded, rateFor, quote, reload: load };
};

export default useStayRates;
