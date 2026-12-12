import { useCallback, useEffect, useRef, useState } from 'react';
import supabase from '../supabaseClient';

/**
 * Units on hand per inventory item at one location (e.g. the bar), kept current:
 * it refreshes when any stock row for that location changes, and every 20 seconds as a fallback.
 * Returns { stock: { [inventory_item_id]: number }, reload }.
 */
const useLiveStock = (location) => {
  const [stock, setStock] = useState({});
  const timer = useRef(null);

  const reload = useCallback(async () => {
    if (!location) return;
    const { data, error } = await supabase.from('department_stock').select('item_id, current_stock').eq('department_name', location);
    if (error) return;
    setStock(Object.fromEntries((data || []).map((r) => [r.item_id, Number(r.current_stock) || 0])));
  }, [location]);

  useEffect(() => {
    reload();
    const again = () => { clearTimeout(timer.current); timer.current = setTimeout(reload, 300); };
    const channel = supabase.channel(`live-stock-${location}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'department_stock' }, again)
      .subscribe();
    const poll = setInterval(reload, 20000);
    return () => { clearTimeout(timer.current); clearInterval(poll); supabase.removeChannel(channel); };
  }, [location, reload]);

  return { stock, reload };
};

export default useLiveStock;
