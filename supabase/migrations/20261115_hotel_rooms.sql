-- Hotel rooms and nightly rates, copied from the printed Daily Sheet (43 rooms, no other blocks).
-- Safe to run more than once: a room that already exists (same room number) keeps its id and
-- history and only has its type, price and block set; a missing room is added as Available.
-- Rooms that are NOT on the sheet are left alone and listed by the last query for you to review.
-- Run in the Supabase SQL editor.

DROP TABLE IF EXISTS pg_temp.sheet_rooms;
CREATE TEMP TABLE sheet_rooms AS
  SELECT n AS room_number, t AS type, p AS price, c AS capacity FROM (
    SELECT unnest(ARRAY[201,207,221,301,307,319,321,323,325]) AS n, 'Standard'::TEXT AS t, 350 AS p, 2 AS c
    UNION ALL SELECT unnest(ARRAY[202,205,206,208,210,223,225,227,229,302,303,305,306,308,310,312,318,327,329]), 'Executive', 450, 2
    UNION ALL SELECT unnest(ARRAY[204,209,215,217,304,314,315,316,317,331,333,335]), 'Superior', 550, 2
    UNION ALL SELECT 231, 'One Bedroom Apartment', 800, 3
    UNION ALL SELECT unnest(ARRAY[212,214]), 'Two Bedroom Apartment', 900, 4
  ) x;

DO $$
DECLARE
  r RECORD;
  new_id BIGINT;
BEGIN
  FOR r IN SELECT * FROM sheet_rooms LOOP
    UPDATE public.rooms SET type = r.type, price = r.price, block = 'Main Block', updated_at = now()
    WHERE room_number = r.room_number;
    IF NOT FOUND THEN
      -- rooms.id has no default: use the room number, or the next free id if it is taken
      new_id := CASE WHEN EXISTS (SELECT 1 FROM public.rooms WHERE id = r.room_number)
                     THEN (SELECT max(id) + 1 FROM public.rooms) ELSE r.room_number END;
      INSERT INTO public.rooms (id, room_number, type, status, price, capacity, block)
      VALUES (new_id, r.room_number, r.type, 'Available', r.price, r.capacity, 'Main Block');
    END IF;
  END LOOP;
END $$;

-- Rooms in the system that are not on the sheet (for example an old Aquarian block). Review before removing.
SELECT id, room_number, type, block, status, price FROM public.rooms
WHERE room_number NOT IN (SELECT room_number FROM sheet_rooms) ORDER BY room_number;
