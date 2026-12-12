-- Tests for 20261207_auto_cleaning_tasks.sql. Run after all migrations on a mock-auth Postgres.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000a1', 'hk@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES ('00000000-0000-0000-0000-0000000000a1', 'Abena HK', 'staff', 'Housekeeping');
DO $$
DECLARE n int; t record;
BEGIN
  UPDATE rooms SET housekeeping_status = 'Clean' WHERE id IN (201, 202);
  DELETE FROM tasks;
  -- a guest leaves room 201: it becomes dirty and a task appears
  UPDATE rooms SET status = 'Occupied', guest = 'X' WHERE id = 201;
  UPDATE rooms SET status = 'Available', guest = NULL, housekeeping_status = 'Dirty' WHERE id = 201;
  SELECT * INTO t FROM tasks WHERE room = 'Room 201';
  IF NOT FOUND OR t.status <> 'Pending' OR t.priority <> 'Medium' OR t.description NOT LIKE 'Clean Room 201%checked out' THEN RAISE EXCEPTION 'task wrong: %', t; END IF;
  IF (SELECT count(*) FROM notifications WHERE user_id = '00000000-0000-0000-0000-0000000000a1' AND data ->> 'kind' = 'cleaning_task') <> 1 THEN RAISE EXCEPTION 'housekeeping not told'; END IF;
  -- no duplicate while one is open
  UPDATE rooms SET housekeeping_status = 'Clean' WHERE id = 201;
  UPDATE rooms SET housekeeping_status = 'Dirty' WHERE id = 201;
  IF (SELECT count(*) FROM tasks WHERE room = 'Room 201') <> 1 THEN RAISE EXCEPTION 'duplicate task'; END IF;
  -- a guest is due in room 202 today: urgent
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (202, 202, 'Arriving', now(), now() + interval '2 days', 'Reserved', 'Executive', 450);
  UPDATE rooms SET housekeeping_status = 'Dirty' WHERE id = 202;
  IF (SELECT priority FROM tasks WHERE room = 'Room 202') <> 'High' THEN RAISE EXCEPTION 'arrival not prioritised'; END IF;
  -- once the earlier task is done, the next checkout makes a new one
  UPDATE tasks SET status = 'Completed' WHERE room = 'Room 201';
  UPDATE rooms SET housekeeping_status = 'Clean' WHERE id = 201;
  UPDATE rooms SET housekeeping_status = 'Dirty' WHERE id = 201;
  IF (SELECT count(*) FROM tasks WHERE room = 'Room 201') <> 2 THEN RAISE EXCEPTION 'no new task after completion'; END IF;
END $$;
\echo cleaning_tasks: ok
