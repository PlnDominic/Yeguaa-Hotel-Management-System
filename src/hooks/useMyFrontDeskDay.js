import { useCallback, useEffect, useRef, useState } from 'react';
import supabase from '../supabaseClient';
import { accraDate } from './useMyDay';

/** The signed-in receptionist's figures for the running business day. Also runs the midnight catch-up (as the bar's does). */
const useMyFrontDeskDay = () => {
  const [summary, setSummary] = useState(null);
  const [error, setError] = useState('');
  const dayRef = useRef(accraDate());

  const reload = useCallback(async () => {
    const { data, error: e } = await supabase.rpc('frontdesk_my_day');
    if (e) { setError(e.message); return null; }
    setError(''); setSummary(data);
    return data;
  }, []);

  const sweep = useCallback(async () => {
    await supabase.rpc('close_overdue_frontdesk_days');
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

export default useMyFrontDeskDay;
