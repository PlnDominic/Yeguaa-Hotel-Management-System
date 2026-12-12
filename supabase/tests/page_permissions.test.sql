-- Tests for 20261121_page_permissions.sql. See fixtures/page_permissions_fixture.sql for the setup.
\set ON_ERROR_STOP 1
GRANT ALL ON ALL TABLES IN SCHEMA public TO authenticated;
INSERT INTO auth.users VALUES ('00000000-0000-0000-0000-00000000000a','a'),('00000000-0000-0000-0000-00000000000b','s'),('00000000-0000-0000-0000-00000000000c','m');
INSERT INTO user_profiles(user_id,role,department) VALUES ('00000000-0000-0000-0000-00000000000a','admin','Management'),('00000000-0000-0000-0000-00000000000b','staff','Front Desk'),('00000000-0000-0000-0000-00000000000c','manager','Management');
INSERT INTO rooms VALUES (1,'Available'); INSERT INTO recipes VALUES (1,'x');
CREATE FUNCTION pg_temp.check(label TEXT, who TEXT, sql TEXT, expect_rows INT DEFAULT NULL, expect_error BOOLEAN DEFAULT false)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE n INT; failed BOOLEAN := false;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', who, false);
  BEGIN EXECUTE 'SET LOCAL ROLE authenticated'; EXECUTE sql; GET DIAGNOSTICS n = ROW_COUNT;
  EXCEPTION WHEN OTHERS THEN failed := true; END;
  EXECUTE 'RESET ROLE';
  IF expect_error AND NOT failed THEN RAISE EXCEPTION 'FAIL %: expected an error', label; END IF;
  IF NOT expect_error AND failed THEN RAISE EXCEPTION 'FAIL %: unexpected error', label; END IF;
  IF expect_rows IS NOT NULL AND NOT failed AND n <> expect_rows THEN RAISE EXCEPTION 'FAIL %: expected % rows, got %', label, expect_rows, n; END IF;
  RAISE NOTICE 'ok  %', label;
END $$;
\set A '''00000000-0000-0000-0000-00000000000a'''
\set S '''00000000-0000-0000-0000-00000000000b'''
\set M '''00000000-0000-0000-0000-00000000000c'''
BEGIN;
SELECT pg_temp.check('staff without overrides can edit rooms', :S, $q$UPDATE rooms SET status='Dirty'$q$, 1);
SELECT pg_temp.check('staff cannot grant themselves page access', :S, $q$INSERT INTO user_page_permissions(user_id,page_key,can_view,can_edit) VALUES (auth.uid(),'rooms',true,true)$q$, NULL, true);
SELECT pg_temp.check('admin saves a view-only rooms row for staff', :A, $q$INSERT INTO user_page_permissions(user_id,page_key,can_view) VALUES ('00000000-0000-0000-0000-00000000000b','rooms',true)$q$, 1);
SELECT pg_temp.check('actions without view are rejected', :A, $q$INSERT INTO user_page_permissions(user_id,page_key,can_edit) VALUES ('00000000-0000-0000-0000-00000000000b','tasks',true)$q$, NULL, true);
SELECT pg_temp.check('view-only staff cannot edit rooms', :S, $q$UPDATE rooms SET status='Clean'$q$, 0);
SELECT pg_temp.check('view-only staff cannot create rooms', :S, $q$INSERT INTO rooms VALUES (2,'x')$q$, NULL, true);
SELECT pg_temp.check('view-only staff cannot delete rooms', :S, $q$DELETE FROM rooms$q$, 0);
SELECT pg_temp.check('view-only staff can still read rooms', :S, $q$SELECT * FROM rooms$q$, 1);
SELECT pg_temp.check('other pages unaffected (tasks create)', :S, $q$INSERT INTO tasks VALUES (1,'t')$q$, 1);
SELECT pg_temp.check('staff reads own permission rows', :S, $q$SELECT * FROM user_page_permissions$q$, 1);
SELECT pg_temp.check('manager is never restricted', :M, $q$UPDATE rooms SET status='Clean'$q$, 1);
SELECT pg_temp.check('admin edits staff to allow edit', :A, $q$UPDATE user_page_permissions SET can_edit=true WHERE page_key='rooms'$q$, 1);
SELECT pg_temp.check('staff can edit rooms after grant', :S, $q$UPDATE rooms SET status='Clean'$q$, 1);
SELECT pg_temp.check('staff still cannot delete rooms', :S, $q$DELETE FROM rooms$q$, 0);
SELECT pg_temp.check('recipes visible with no row', :S, $q$SELECT * FROM recipes$q$, 1);
SELECT pg_temp.check('admin hides recipes from staff', :A, $q$INSERT INTO user_page_permissions(user_id,page_key) VALUES ('00000000-0000-0000-0000-00000000000b','recipes')$q$, 1);
SELECT pg_temp.check('recipes hidden without view', :S, $q$SELECT * FROM recipes$q$, 0);
SELECT pg_temp.check('staff cannot delete permission rows', :S, $q$DELETE FROM user_page_permissions$q$, 0);
ROLLBACK;
