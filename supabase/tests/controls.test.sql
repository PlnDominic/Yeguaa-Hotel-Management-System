-- Tests for 20261101_controls_and_lockdown.sql (run after the full setup on a mock-auth Postgres).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'admin@x'),
  ('00000000-0000-0000-0000-00000000000b', 'staff@x'),
  ('00000000-0000-0000-0000-00000000000c', 'mgr@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'Admin', 'admin', 'Management'),
  ('00000000-0000-0000-0000-00000000000b', 'Staff', 'staff', 'Front Desk'),
  ('00000000-0000-0000-0000-00000000000c', 'Mgr', 'manager', 'Management');
INSERT INTO rooms (id, room_number, type, status, price, capacity) VALUES (1, 101, 'Std', 'Occupied', 100, 2), (2, 102, 'Std', 'Available', 100, 2);
INSERT INTO restaurant_menu_items (id, name, price) VALUES (gen_random_uuid(), 'Jollof', 50);
INSERT INTO guests (name, room, check_in, check_out, status) VALUES ('Ama', '101', now(), now() + interval '1 day', 'Checked In');
GRANT ALL ON ALL TABLES IN SCHEMA public TO authenticated;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO authenticated;
GRANT SELECT, INSERT ON public.pool_visits TO anon;
-- the blanket grant above must not hide the real privileges of the controls tables
REVOKE ALL ON public.audit_log, public.red_flags, public.approval_requests FROM authenticated;
GRANT SELECT ON public.audit_log TO authenticated;
GRANT SELECT, UPDATE ON public.red_flags TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.approval_requests TO authenticated;

CREATE FUNCTION pg_temp.act(u TEXT) RETURNS VOID LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.role', 'authenticated', false);
$$;
CREATE FUNCTION pg_temp.check(label TEXT, who TEXT, sql TEXT, expect_rows INT DEFAULT NULL, expect_error BOOLEAN DEFAULT false, db_role TEXT DEFAULT 'authenticated')
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE n INT; failed BOOLEAN := false;
BEGIN
  PERFORM pg_temp.act(who);
  BEGIN
    EXECUTE 'SET LOCAL ROLE ' || db_role;
    EXECUTE sql;
    GET DIAGNOSTICS n = ROW_COUNT;
  EXCEPTION WHEN OTHERS THEN failed := true;
  END;
  EXECUTE 'RESET ROLE';
  IF expect_error AND NOT failed THEN RAISE EXCEPTION 'FAIL %: expected an error', label; END IF;
  IF NOT expect_error AND failed THEN RAISE EXCEPTION 'FAIL %: unexpected error', label; END IF;
  IF expect_rows IS NOT NULL AND NOT failed AND n <> expect_rows THEN RAISE EXCEPTION 'FAIL %: expected % rows, got %', label, expect_rows, n; END IF;
  RAISE NOTICE 'ok  %', label;
END $$;

\set A '''00000000-0000-0000-0000-00000000000a'''
\set S '''00000000-0000-0000-0000-00000000000b'''
\set M '''00000000-0000-0000-0000-00000000000c'''
\set NOBODY '''00000000-0000-0000-0000-0000000000ff'''

-- A. anonymous lockdown
SELECT pg_temp.check('anon cannot read guests', :NOBODY, 'SELECT * FROM guests', expect_error => true, db_role => 'anon');
SELECT pg_temp.check('anon cannot touch tasks', :NOBODY, 'DELETE FROM tasks', expect_error => true, db_role => 'anon');
SELECT pg_temp.check('anon cannot read service_requests', :NOBODY, 'SELECT * FROM service_requests', expect_error => true, db_role => 'anon');
SELECT pg_temp.check('signed-in staff can read guests', :S, 'SELECT * FROM guests', expect_rows => 1);
SELECT pg_temp.check('signed-in staff can add a task', :S, $$INSERT INTO tasks (room, description, priority, status) VALUES ('101', 'Clean', 'Low', 'Pending')$$, expect_rows => 1);

-- C. price control
SELECT pg_temp.check('staff cannot change room price', :S, 'UPDATE rooms SET price = 10 WHERE id = 1', expect_error => true);
SELECT pg_temp.check('staff cannot change menu price', :S, 'UPDATE restaurant_menu_items SET price = 1', expect_error => true);
SELECT pg_temp.check('staff can still change room status', :S, $$UPDATE rooms SET status = 'Cleaning' WHERE id = 2$$, expect_rows => 1);
SELECT pg_temp.check('manager can change room price', :M, 'UPDATE rooms SET price = 120 WHERE id = 1', expect_rows => 1);

-- B. audit trail
DO $$ BEGIN
  IF (SELECT count(*) FROM audit_log WHERE table_name = 'rooms' AND action = 'UPDATE' AND 'price' = ANY (changed_cols)) <> 1 THEN
    RAISE EXCEPTION 'FAIL: price change not audited'; END IF;
  IF (SELECT actor_email FROM audit_log WHERE table_name = 'rooms' AND 'price' = ANY (changed_cols)) <> 'mgr@x' THEN
    RAISE EXCEPTION 'FAIL: audit row does not name the manager'; END IF;
  RAISE NOTICE 'ok  price change audited with the manager named';
END $$;
SELECT pg_temp.check('staff cannot read audit log', :S, 'SELECT * FROM audit_log', expect_rows => 0);
SELECT pg_temp.check('manager can read audit log', :M, 'SELECT * FROM audit_log', expect_error => false);
SELECT pg_temp.check('admin cannot edit audit log', :A, 'UPDATE audit_log SET actor_email = ''x''', expect_error => true);
SELECT pg_temp.check('admin cannot delete audit log', :A, 'DELETE FROM audit_log', expect_error => true);
SELECT pg_temp.check('nobody can truncate audit log', :A, 'TRUNCATE audit_log', expect_error => true);
SELECT pg_temp.check('staff cannot insert into audit log', :S, $$INSERT INTO audit_log (table_name, action) VALUES ('x','y')$$, expect_error => true);
DO $$ BEGIN
  BEGIN EXECUTE 'DELETE FROM audit_log'; RAISE EXCEPTION 'FAIL: superuser delete succeeded';
  EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  even the database owner cannot delete audit rows'; END;
END $$;

-- D. approvals
SELECT pg_temp.check('staff can request a void', :S, $$INSERT INTO approval_requests (kind, reason, amount) VALUES ('void', 'Wrong table', 40)$$, expect_rows => 1);
SELECT pg_temp.check('reason is mandatory', :S, $$INSERT INTO approval_requests (kind, reason) VALUES ('refund', '')$$, expect_error => true);
SELECT pg_temp.check('a forged requester is overwritten with the real user', :S, $$INSERT INTO approval_requests (kind, reason, requested_by) VALUES ('void', 'Not mine', '00000000-0000-0000-0000-00000000000c')$$, expect_rows => 1);
DO $$ BEGIN
  IF (SELECT requested_by FROM approval_requests WHERE reason = 'Not mine') <> '00000000-0000-0000-0000-00000000000b'::uuid THEN
    RAISE EXCEPTION 'FAIL: requester was forged'; END IF;
  RAISE NOTICE 'ok  requester is always the signed-in user';
END $$;
SELECT pg_temp.check('staff cannot approve', :S, $$UPDATE approval_requests SET status = 'approved'$$, expect_rows => 0);
SELECT pg_temp.check('manager cannot approve own request', :M,
  $$WITH r AS (INSERT INTO approval_requests (kind, reason) VALUES ('discount', 'Regular guest') RETURNING id)
    UPDATE approval_requests SET status = 'approved' WHERE id IN (SELECT id FROM r)$$, expect_rows => 0);
SELECT pg_temp.check('manager approves staff request', :M, $$UPDATE approval_requests SET status = 'approved', decision_note = 'ok' WHERE reason = 'Wrong table'$$, expect_rows => 1);
SELECT pg_temp.check('decision is final', :A, $$UPDATE approval_requests SET status = 'rejected' WHERE reason = 'Wrong table'$$, expect_error => true);
SELECT pg_temp.check('approval cannot be deleted', :A, 'DELETE FROM approval_requests', expect_error => true);
DO $$ BEGIN
  IF (SELECT decided_by FROM approval_requests WHERE reason = 'Wrong table') IS DISTINCT FROM '00000000-0000-0000-0000-00000000000c'::uuid THEN
    RAISE EXCEPTION 'FAIL: decided_by not recorded'; END IF;
  RAISE NOTICE 'ok  approver recorded';
END $$;
SELECT pg_temp.check('self-approval blocked by trigger for the manager himself', :M,
  $$UPDATE approval_requests SET status = 'approved' WHERE reason = 'Regular guest'$$, expect_error => true);

-- E. red flags
INSERT INTO pool_visits (guest_name, amount) VALUES ('Friend', 0);
INSERT INTO inventory_categories (id, name) VALUES (gen_random_uuid(), 'Bar') ON CONFLICT DO NOTHING;
SELECT pg_temp.check('staff cannot run the checks', :S, 'SELECT detect_red_flags(7)', expect_error => true);
SELECT pg_temp.check('manager runs the checks', :M, 'SELECT detect_red_flags(7)', expect_error => false);
DO $$
DECLARE n INT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'occupied_no_bill') THEN RAISE EXCEPTION 'FAIL: unbilled occupied room not flagged'; END IF;
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'price_change') THEN RAISE EXCEPTION 'FAIL: price change not flagged'; END IF;
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'free_entry') THEN RAISE EXCEPTION 'FAIL: free pool entry not flagged'; END IF;
  n := public.detect_red_flags(7);
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL: re-running created % duplicate flags', n; END IF;
  RAISE NOTICE 'ok  rules fire once and are not duplicated';
END $$;
SELECT pg_temp.check('staff cannot read red flags', :S, 'SELECT * FROM red_flags', expect_rows => 0);
SELECT pg_temp.check('resolving needs a note', :M, $$UPDATE red_flags SET status = 'resolved' WHERE rule = 'free_entry'$$, expect_error => true);
SELECT pg_temp.check('manager resolves with a note', :M, $$UPDATE red_flags SET status = 'resolved', note = 'Owner''s guest' WHERE rule = 'free_entry'$$, expect_rows => 1);
SELECT pg_temp.check('flag details cannot be rewritten', :M, $$UPDATE red_flags SET summary = 'nothing here'$$, expect_error => true);
SELECT pg_temp.check('red flags cannot be deleted', :A, 'DELETE FROM red_flags', expect_error => true);
\echo ALL CONTROLS TESTS PASSED
