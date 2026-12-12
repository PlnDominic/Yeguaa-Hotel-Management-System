-- Tests for 20261127_housekeeping_workflow.sql. Run after all migrations on a mock-auth Postgres (see finance.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000c1', 'maid@x'), ('00000000-0000-0000-0000-0000000000c2', 'hkm@x'), ('00000000-0000-0000-0000-0000000000c3', 'front@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000c1', 'Maid', 'staff', 'Housekeeping'),
  ('00000000-0000-0000-0000-0000000000c2', 'HK Manager', 'housekeeping_manager', 'Housekeeping'),
  ('00000000-0000-0000-0000-0000000000c3', 'Front', 'staff', 'Front Desk');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

DO $$
DECLARE maid TEXT := '00000000-0000-0000-0000-0000000000c1'; hkm TEXT := '00000000-0000-0000-0000-0000000000c2';
  rid bigint := (SELECT id FROM rooms ORDER BY id LIMIT 1); tid int; k1 uuid; k2 uuid; rep jsonb;
BEGIN
  -- tasks: staff can submit but not complete; the manager completes; staff cannot reopen
  PERFORM pg_temp.as_user(maid);
  INSERT INTO tasks (room, description, priority, status) VALUES ('101', 'Deep clean', 'High', 'Pending') RETURNING id INTO tid;
  UPDATE tasks SET status = 'In Progress' WHERE id = tid;
  UPDATE tasks SET status = 'Awaiting Check' WHERE id = tid;
  IF (SELECT submitted_by::text FROM tasks WHERE id = tid) <> maid THEN RAISE EXCEPTION 'submitter not recorded'; END IF;
  BEGIN UPDATE tasks SET status = 'Completed' WHERE id = tid; RAISE EXCEPTION 'staff completed a task'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN INSERT INTO tasks (room, description, priority, status) VALUES ('102', 'x', 'Low', 'Completed'); RAISE EXCEPTION 'staff created a completed task';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(hkm);
  UPDATE tasks SET status = 'Completed' WHERE id = tid;
  IF (SELECT completed_by::text FROM tasks WHERE id = tid) <> hkm OR (SELECT completed_at FROM tasks WHERE id = tid) IS NULL THEN RAISE EXCEPTION 'approver not recorded'; END IF;
  PERFORM pg_temp.as_user(maid);
  BEGIN UPDATE tasks SET status = 'In Progress' WHERE id = tid; RAISE EXCEPTION 'staff reopened a completed task'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(hkm);
  UPDATE tasks SET status = 'In Progress' WHERE id = tid;   -- the manager can send it back
  IF (SELECT completed_by FROM tasks WHERE id = tid) IS NOT NULL THEN RAISE EXCEPTION 'completion stamp not cleared'; END IF;

  -- room cleaning: maid -> Awaiting Inspection ok; Inspected / Clean / Out of Service refused; manager approves
  PERFORM pg_temp.as_user(maid);
  UPDATE rooms SET housekeeping_status = 'Dirty' WHERE id = rid;
  UPDATE rooms SET housekeeping_status = 'Awaiting Inspection' WHERE id = rid;
  BEGIN UPDATE rooms SET housekeeping_status = 'Inspected' WHERE id = rid; RAISE EXCEPTION 'maid inspected a room'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN UPDATE rooms SET housekeeping_status = 'Clean' WHERE id = rid; RAISE EXCEPTION 'maid marked clean'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN UPDATE rooms SET housekeeping_status = 'Out of Service' WHERE id = rid; RAISE EXCEPTION 'maid took room out of service'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(hkm);
  UPDATE rooms SET housekeeping_status = 'Inspected' WHERE id = rid;

  -- maintenance: staff open + progress, cannot resolve/cancel; manager resolves; room returns to Available + Awaiting Inspection
  PERFORM pg_temp.as_user(maid);
  UPDATE rooms SET status = 'Maintenance' WHERE id = rid;
  INSERT INTO maintenance_tickets (room_id, title) VALUES (rid, 'Leaking tap') RETURNING id INTO k1;
  INSERT INTO maintenance_tickets (room_id, title) VALUES (rid, 'Broken lock') RETURNING id INTO k2;
  UPDATE maintenance_tickets SET status = 'In Progress' WHERE id = k1;
  BEGIN UPDATE maintenance_tickets SET status = 'Resolved' WHERE id = k1; RAISE EXCEPTION 'staff resolved a ticket'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN UPDATE maintenance_tickets SET status = 'Cancelled' WHERE id = k1; RAISE EXCEPTION 'staff cancelled a ticket'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(hkm);
  UPDATE maintenance_tickets SET status = 'Resolved' WHERE id = k1;
  IF (SELECT status FROM rooms WHERE id = rid) <> 'Maintenance' THEN RAISE EXCEPTION 'room released while a ticket is still open'; END IF;
  UPDATE maintenance_tickets SET status = 'Resolved' WHERE id = k2;
  IF (SELECT status || '|' || housekeeping_status FROM rooms WHERE id = rid) <> 'Available|Awaiting Inspection' THEN RAISE EXCEPTION 'room not released for inspection: %', (SELECT status || housekeeping_status FROM rooms WHERE id = rid); END IF;
  IF (SELECT resolved_by::text FROM maintenance_tickets WHERE id = k2) <> hkm THEN RAISE EXCEPTION 'resolver not recorded'; END IF;
  -- a room that is not ready is refused at check-in time by the existing gate; here: not in the ready list
  IF (SELECT housekeeping_status FROM rooms WHERE id = rid) IN ('Clean', 'Inspected') THEN RAISE EXCEPTION 'awaiting-inspection room counted as ready'; END IF;

  -- report
  rep := public.housekeeping_daily_report();
  IF (rep ->> 'tickets_resolved')::int <> 2 OR (rep ->> 'tickets_open')::int <> 0 OR (rep ->> 'rooms_in_maintenance')::int <> 0 OR (rep -> 'rooms_by_status' ->> 'Awaiting Inspection')::int <> 1 THEN
    RAISE EXCEPTION 'report wrong: %', rep; END IF;
  PERFORM pg_temp.as_user(maid);
  BEGIN PERFORM public.housekeeping_daily_report(); RAISE EXCEPTION 'staff saw the report'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  RAISE NOTICE 'housekeeping_workflow: ok';
END $$;
