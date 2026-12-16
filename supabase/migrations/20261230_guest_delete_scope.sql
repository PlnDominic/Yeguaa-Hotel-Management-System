-- Deleting a guest removed other guests too. The purge followed phone, email and name matches from every
-- row it had already collected, so one shared number (a front-desk line, "0000000000", a family phone) or a
-- placeholder email pulled in every unrelated guest on it, then their invoices, payments and journals.
--
-- Now: contact and name matching starts only from the selected guest and only reaches that guest's own
-- bookings, check-ins and waitlist entries (the name must agree too). Other guest rows are never matched by
-- contact. Profiles, notes and SMS logs shared with another guest are kept. If the set still contains
-- another guest, the function refuses and deletes nothing.
BEGIN;

CREATE OR REPLACE FUNCTION public.permanently_delete_guest(p_guest UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  root JSONB;
  relation RECORD;
  edge RECORD;
  removed INTEGER;
  previous_count INTEGER;
  pending_count INTEGER;
  deleted_ids JSONB;
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_is_active_staff() OR NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an active administrator can permanently delete guests' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(20261118);
  SELECT to_jsonb(g) INTO root FROM public.guests g WHERE id = p_guest FOR UPDATE;
  IF root IS NULL THEN RAISE EXCEPTION 'Guest no longer exists' USING ERRCODE = 'P0002'; END IF;

  DROP TABLE IF EXISTS pg_temp.guest_purge_rows;
  DROP TABLE IF EXISTS pg_temp.guest_purge_targets;
  DROP TABLE IF EXISTS pg_temp.guest_purge_triggers;
  CREATE TEMP TABLE guest_purge_rows (table_name TEXT, key_name TEXT, key_value TEXT, body JSONB,
    PRIMARY KEY (table_name, key_value)) ON COMMIT DROP;
  CREATE TEMP TABLE guest_purge_targets (LIKE guest_purge_rows INCLUDING ALL) ON COMMIT DROP;
  CREATE TEMP TABLE guest_purge_triggers (table_name TEXT, trigger_name TEXT, enabled "char") ON COMMIT DROP;

  FOR relation IN
    SELECT c.relname AS table_name, a.attname AS key_name
    FROM pg_constraint pk JOIN pg_class c ON c.oid = pk.conrelid
    JOIN pg_namespace ns ON ns.oid = c.relnamespace
    JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = pk.conkey[1]
    WHERE ns.nspname = 'public' AND pk.contype = 'p' AND cardinality(pk.conkey) = 1
      AND c.relkind = 'r' AND a.attname IN ('id', 'guest_key')
      AND c.relname NOT IN ('rooms', 'user_profiles', 'staff', 'access_requests', 'push_subscriptions',
        'gl_accounts', 'bank_accounts', 'inventory_items', 'inventory_suppliers', 'restaurant_menu_items',
        'restaurant_categories', 'restaurant_tables', 'services', 'permissions', 'alert_recipients')
    ORDER BY c.relname
  LOOP
    EXECUTE format('LOCK TABLE public.%I IN SHARE ROW EXCLUSIVE MODE', relation.table_name);
    EXECUTE format('INSERT INTO pg_temp.guest_purge_rows SELECT %L, %L, r.%I::text, to_jsonb(r) FROM public.%I r',
      relation.table_name, relation.key_name, relation.key_name, relation.table_name);
  END LOOP;

  INSERT INTO pg_temp.guest_purge_targets SELECT * FROM pg_temp.guest_purge_rows
    WHERE table_name = 'guests' AND key_value = p_guest::TEXT;

  LOOP
    SELECT count(*) INTO previous_count FROM pg_temp.guest_purge_targets;
    INSERT INTO pg_temp.guest_purge_targets
    SELECT candidate.* FROM pg_temp.guest_purge_rows candidate
    WHERE EXISTS (
      SELECT 1 FROM pg_temp.guest_purge_targets target WHERE
        (target.table_name = 'guests' AND target.key_value = p_guest::TEXT AND
          candidate.table_name IN ('reservations', 'checkin_records', 'waitlist_entries') AND
          nullif(public.purge_guest_name(target.body->>'name'), '') =
            public.purge_guest_name(coalesce(candidate.body->>'guest_name', candidate.body->>'name')) AND (
            (public.purge_guest_phone(target.body->>'phone') <> '' AND
             public.purge_guest_phone(target.body->>'phone') =
             public.purge_guest_phone(coalesce(candidate.body->>'phone', candidate.body->>'guest_phone'))) OR
            (nullif(lower(btrim(target.body->>'email')), '') =
             nullif(lower(btrim(coalesce(candidate.body->>'email', candidate.body->>'guest_email'))), '')) OR
            (coalesce(target.body->>'email', '') = '' AND public.purge_guest_phone(target.body->>'phone') = '' AND
             coalesce(candidate.body->>'email', candidate.body->>'guest_email', '') = '' AND
             public.purge_guest_phone(coalesce(candidate.body->>'phone', candidate.body->>'guest_phone')) = ''))
          AND NOT EXISTS (SELECT 1 FROM pg_temp.guest_purge_rows other
            WHERE other.table_name = 'guests' AND other.key_value <> p_guest::TEXT AND candidate.table_name = 'reservations' AND
              public.purge_guest_name(other.body->>'name') = public.purge_guest_name(candidate.body->>'guest_name') AND
              left(candidate.body->>'check_in_date', 10) = left(other.body->>'check_in', 10) AND
              coalesce(candidate.body->>'room_id', candidate.body->>'room_number') IN (other.body->>'room',
                (SELECT r.room_number::TEXT FROM public.rooms r WHERE r.id::TEXT = other.body->>'room')))) OR
        (target.table_name = 'guests' AND candidate.body->>'guest_id' = target.key_value) OR
        (target.table_name = 'reservations' AND candidate.body->>'reservation_id' = target.key_value) OR
        (target.table_name = 'guests' AND nullif(target.body->>'folio_stay_id', '') = candidate.body->>'stay_id') OR
        (candidate.body->>'source_table' = target.table_name AND candidate.body->>'source_id' = target.key_value) OR
        (candidate.body->>'subject_table' = target.table_name AND candidate.body->>'subject_id' = target.key_value) OR
        (candidate.table_name = 'approval_requests' AND target.table_name = 'guests' AND
          (candidate.body->>'subject_table' = 'checkout_stays' OR candidate.body->>'subject_table' LIKE 'checkout_payment:%') AND
          candidate.body->>'subject_id' = nullif(target.body->>'folio_stay_id', '')) OR
        (candidate.body->>'table_name' = target.table_name AND candidate.body->>'row_id' = target.key_value) OR
        (candidate.table_name = 'lifecycle_sms_events' AND
          candidate.body->>'source' = CASE target.table_name WHEN 'guests' THEN 'guest' WHEN 'reservations' THEN 'reservation' END AND
          candidate.body->>'source_id' = target.key_value) OR
        (candidate.table_name IN ('guest_profiles', 'guest_notes') AND target.table_name = 'guests' AND
          target.key_value = p_guest::TEXT AND (
          candidate.body->>'guest_key' = 'p:' || nullif(public.purge_guest_phone(target.body->>'phone'), '') OR
          candidate.body->>'guest_key' = 'e:' || nullif(lower(btrim(target.body->>'email')), '') OR
          (coalesce(target.body->>'email', '') = '' AND public.purge_guest_phone(target.body->>'phone') = '' AND
            candidate.body->>'guest_key' = 'n:' || nullif(public.purge_guest_name(target.body->>'name'), ''))
        ) AND NOT EXISTS (SELECT 1 FROM pg_temp.guest_purge_rows other
          WHERE other.table_name = 'guests' AND other.key_value <> p_guest::TEXT AND
            candidate.body->>'guest_key' IN ('p:' || nullif(public.purge_guest_phone(other.body->>'phone'), ''),
              'e:' || nullif(lower(btrim(other.body->>'email')), ''),
              'n:' || nullif(public.purge_guest_name(other.body->>'name'), '')))) OR
        (candidate.table_name = 'sms_logs' AND target.table_name = 'guests' AND target.key_value = p_guest::TEXT AND
          NOT EXISTS (SELECT 1 FROM pg_temp.guest_purge_rows other WHERE other.table_name = 'guests' AND
            other.key_value <> p_guest::TEXT AND
            public.purge_guest_phone(other.body->>'phone') = public.purge_guest_phone(target.body->>'phone')) AND
          nullif(public.purge_guest_phone(target.body->>'phone'), '') = public.purge_guest_phone(candidate.body->>'phone')) OR
        (target.table_name = 'gl_journals' AND candidate.table_name = 'approval_requests' AND
          target.body->>'approval_id' = candidate.key_value) OR
        (candidate.table_name = 'notifications' AND (
          (target.table_name = 'guests' AND (candidate.body->'data' @> jsonb_build_object('guest_id', target.key_value) OR
            candidate.body->'data' @> jsonb_build_object('guestId', target.key_value))) OR
          (target.table_name = 'reservations' AND (candidate.body->'data' @> jsonb_build_object('reservation_id', target.key_value) OR
            candidate.body->'data' @> jsonb_build_object('reservationId', target.key_value)))
        )) OR
        (candidate.table_name = 'audit_log' AND candidate.body->>'table_name' = 'rooms' AND target.table_name = 'guests' AND
          candidate.body->>'row_id' = target.body->>'room' AND
          (candidate.body->'old_data'->>'guest' = target.body->>'name' OR candidate.body->'new_data'->>'guest' = target.body->>'name')) OR
        (target.table_name = 'guests' AND candidate.table_name IN ('invoices', 'checkout_settlements', 'reservations') AND
          nullif(public.purge_guest_name(target.body->>'name'), '') = public.purge_guest_name(candidate.body->>'guest_name') AND
          left(candidate.body->>'check_in_date', 10) = left(target.body->>'check_in', 10) AND
          coalesce(candidate.body->>'room_id', candidate.body->>'room_number') IN (target.body->>'room',
            (SELECT r.room_number::TEXT FROM public.rooms r WHERE r.id::TEXT = target.body->>'room')))
    ) ON CONFLICT DO NOTHING;

    FOR edge IN
      SELECT child.relname AS child_table, parent.relname AS parent_table,
        string_agg(format('candidate.body->>%L = target.body->>%L', ca.attname, pa.attname), ' AND ') AS predicate
      FROM pg_constraint fk
      JOIN pg_class child ON child.oid = fk.conrelid JOIN pg_namespace cn ON cn.oid = child.relnamespace
      JOIN pg_class parent ON parent.oid = fk.confrelid JOIN pg_namespace pn ON pn.oid = parent.relnamespace
      CROSS JOIN LATERAL unnest(fk.conkey, fk.confkey) AS keys(child_key, parent_key)
      JOIN pg_attribute ca ON ca.attrelid = child.oid AND ca.attnum = keys.child_key
      JOIN pg_attribute pa ON pa.attrelid = parent.oid AND pa.attnum = keys.parent_key
      WHERE fk.contype = 'f' AND cn.nspname = 'public' AND pn.nspname = 'public'
      GROUP BY fk.oid, child.relname, parent.relname
    LOOP
      EXECUTE format('INSERT INTO pg_temp.guest_purge_targets SELECT candidate.* FROM pg_temp.guest_purge_rows candidate
        WHERE candidate.table_name = %L AND EXISTS (SELECT 1 FROM pg_temp.guest_purge_targets target
        WHERE target.table_name = %L AND %s) ON CONFLICT DO NOTHING', edge.child_table, edge.parent_table, edge.predicate);
    END LOOP;

    SELECT count(*) INTO pending_count FROM pg_temp.guest_purge_targets;
    EXIT WHEN pending_count = previous_count;
  END LOOP;

  SELECT jsonb_agg(key_value) INTO deleted_ids FROM pg_temp.guest_purge_targets WHERE table_name = 'guests';
  -- Deleting one guest must never remove another guest. Anything else in the set means a link was
  -- followed too far, so stop before a single row is touched.
  IF EXISTS (SELECT 1 FROM pg_temp.guest_purge_targets WHERE table_name = 'guests' AND key_value <> p_guest::TEXT) THEN
    RAISE EXCEPTION 'Deleting this guest would also remove another guest. No records have been deleted.'
      USING ERRCODE = '23503';
  END IF;

  FOR relation IN
    SELECT DISTINCT table_name FROM pg_temp.guest_purge_targets UNION SELECT 'rooms' ORDER BY 1
  LOOP
    EXECUTE format('LOCK TABLE public.%I IN ACCESS EXCLUSIVE MODE', relation.table_name);
    INSERT INTO pg_temp.guest_purge_triggers
      SELECT relation.table_name, tgname, tgenabled FROM pg_trigger
      WHERE tgrelid = format('public.%I', relation.table_name)::regclass AND NOT tgisinternal AND tgenabled <> 'D';
    EXECUTE format('ALTER TABLE public.%I DISABLE TRIGGER USER', relation.table_name);
  END LOOP;

  LOOP
    removed := 0;
    FOR relation IN SELECT DISTINCT table_name, key_name FROM pg_temp.guest_purge_targets ORDER BY table_name LOOP
      BEGIN
        EXECUTE format('DELETE FROM public.%I r USING pg_temp.guest_purge_targets target
          WHERE target.table_name = %L AND r.%I::text = target.key_value',
          relation.table_name, relation.table_name, relation.key_name);
        GET DIAGNOSTICS pending_count = ROW_COUNT;
        removed := removed + pending_count;
      EXCEPTION WHEN foreign_key_violation THEN
        CONTINUE;
      END;
    END LOOP;
    EXIT WHEN removed = 0;
  END LOOP;

  FOR relation IN SELECT DISTINCT table_name, key_name FROM pg_temp.guest_purge_targets LOOP
    EXECUTE format('SELECT count(*) FROM public.%I r JOIN pg_temp.guest_purge_targets target
      ON target.table_name = %L AND r.%I::text = target.key_value', relation.table_name, relation.table_name, relation.key_name)
      INTO pending_count;
    IF pending_count <> 0 THEN
      RAISE EXCEPTION 'Cannot remove all linked records from %. No records have been deleted.', relation.table_name;
    END IF;
  END LOOP;

  UPDATE public.rooms r SET guest = NULL, status = 'Available', updated_at = now()
  WHERE EXISTS (SELECT 1 FROM pg_temp.guest_purge_targets t WHERE t.table_name = 'guests' AND t.body->>'room' = r.id::text)
    AND NOT EXISTS (SELECT 1 FROM public.guests g WHERE g.room = r.id::text AND g.status = 'Checked In')
    AND NOT EXISTS (SELECT 1 FROM public.reservations b WHERE b.room_id = r.id AND b.status IN ('Reserved', 'Confirmed', 'Checked In'));

  FOR relation IN SELECT * FROM pg_temp.guest_purge_triggers LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE %s TRIGGER %I', relation.table_name,
      CASE relation.enabled WHEN 'A' THEN 'ALWAYS' WHEN 'R' THEN 'REPLICA' ELSE '' END, relation.trigger_name);
  END LOOP;
  RETURN jsonb_build_object('success', true, 'deleted_guest_ids', deleted_ids, 'deleted_records',
    (SELECT count(*) FROM pg_temp.guest_purge_targets));
END;
$$;
REVOKE ALL ON FUNCTION public.permanently_delete_guest(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.permanently_delete_guest(UUID) TO authenticated;

COMMIT;
