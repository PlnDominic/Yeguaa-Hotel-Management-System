import { useCallback, useEffect, useRef, useState } from 'react';
import supabase from '../supabaseClient';

// Ghana's business day is the Africa/Accra calendar day (UTC+0, no daylight saving).
export const accraDate = (d = new Date()) => new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Accra' }).format(d);

/**
 * The signed-in waiter's figures for the running business day, and whether they have closed it.
 * Also runs the midnight catch-up (close_overdue_days) when it mounts and as soon as the Ghana date changes,
 * so the hard cut at 12:00 AM happens even if nobody is signed in at that moment.
 */
const useMyDay = () => {
  const [summary, setSummary] = useState(null);
  const [error, setError] = useState('');
  const dayRef = useRef(accraDate());

  const reload = useCallback(async () => {
    const { data, error: e } = await supabase.rpc('my_day_summary');
    if (e) { setError(e.message); return null; }
    setError('');
    setSummary(data);
    return data;
  }, []);

  const sweep = useCallback(async () => {
    await supabase.rpc('close_overdue_days');   // harmless when nothing is overdue
    return reload();
  }, [reload]);

  useEffect(() => {
    sweep();
    const timer = setInterval(() => {
      const today = accraDate();
      if (today !== dayRef.current) { dayRef.current = today; sweep(); }
    }, 30000);
    return () => clearInterval(timer);
  }, [sweep]);

  return { summary, closed: !!summary?.closed, error, reload, sweep };
};

export default useMyDay;
