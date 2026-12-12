import { useCallback, useEffect, useRef, useState } from 'react';
import supabase from '../supabaseClient';
import { pendingSaleUnits, subscribe } from '../offline';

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
    // sales made offline are not in the server's numbers yet: take them off here so the cards keep counting down
    const pending = await pendingSaleUnits(location);
    setStock(Object.fromEntries((data || []).map((r) => [r.item_id, Math.max(0, (Number(r.current_stock) || 0) - (pending[r.item_id] || 0))])));
  }, [location]);

  useEffect(() => {
    reload();
    const again = () => { clearTimeout(timer.current); timer.current = setTimeout(reload, 300); };
    const channel = supabase.channel(`live-stock-${location}-${Math.random().toString(36).slice(2)}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'department_stock' }, again)
      .subscribe();
    const poll = setInterval(reload, 20000);
    const unsub = subscribe(again);                 // the offline queue changed (a sale was saved or uploaded)
    window.addEventListener('hms:synced', reload);
    return () => { unsub(); window.removeEventListener('hms:synced', reload); clearTimeout(timer.current); clearInterval(poll); supabase.removeChannel(channel); };
  }, [location, reload]);

  return { stock, reload };
};

export default useLiveStock;
