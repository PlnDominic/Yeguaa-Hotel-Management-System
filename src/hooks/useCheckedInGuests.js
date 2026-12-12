import { useCallback, useEffect, useState } from 'react';
import supabase from '../supabaseClient';

/**
 * The guests who are checked in to a room right now: [{ id, name, room, roomLabel }], by room.
 * `room` is the value stored on the guest (what charges are posted against); `roomLabel` is the room's name for display.
 * Fetched fresh whenever `enabled` turns true and again on `reload()`, so a guest who has just left
 * (or just arrived) is not shown from an old list. The database also refuses charges to rooms without a checked-in guest.
 */
const useCheckedInGuests = (enabled = true) => {
  const [guests, setGuests] = useState([]);
  const [loading, setLoading] = useState(false);

  const reload = useCallback(async () => {
    setLoading(true);
    try {
      const { data } = await supabase.from('guests').select('id, name, room').or('status.eq.checked_in,status.eq.Checked In');
      const withRoom = (data || []).filter((g) => g.room && String(g.room).trim() !== '');
      const numbers = [...new Set(withRoom.map((g) => g.room))];
      let names = {};
      if (numbers.length) {
        const { data: rooms } = await supabase.from('rooms').select('id, room_number, name').in('id', numbers.map(Number).filter(Number.isFinite));
        names = Object.fromEntries((rooms || []).map((r) => [String(r.id), r.name || r.room_number]));
      }
      setGuests(withRoom
        .map((g) => ({ ...g, roomLabel: names[String(g.room)] || g.room }))
        .sort((a, b) => String(a.roomLabel).localeCompare(String(b.roomLabel), undefined, { numeric: true })));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    if (!enabled) return undefined;
    reload();
    window.addEventListener('focus', reload);
    return () => window.removeEventListener('focus', reload);
  }, [enabled, reload]);
  return { guests, loading, reload };
};

export default useCheckedInGuests;
