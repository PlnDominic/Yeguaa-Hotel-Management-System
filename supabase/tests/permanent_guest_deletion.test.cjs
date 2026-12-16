const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require(process.env.PGLITE_TEST_MODULE || '@electric-sql/pglite');

const migration = readFileSync(join(__dirname, '../migrations/20261118_permanent_guest_deletion.sql'), 'utf8');
const scopeMigration = readFileSync(join(__dirname, '../migrations/20261230_guest_delete_scope.sql'), 'utf8');
const guestId = '10000000-0000-0000-0000-000000000001';
const fixture = `
CREATE ROLE anon; CREATE ROLE authenticated;
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('test.uid', true), '')::uuid $$;
CREATE FUNCTION public.app_is_active_staff() RETURNS boolean LANGUAGE sql AS $$ SELECT coalesce(current_setting('test.active', true) = 'yes', false) $$;
CREATE FUNCTION public.app_is_admin() RETURNS boolean LANGUAGE sql AS $$ SELECT coalesce(current_setting('test.admin', true) = 'yes', false) $$;
CREATE TABLE rooms (id bigint PRIMARY KEY, guest text, status text, updated_at timestamptz, room_number bigint);
CREATE TABLE guests (id uuid PRIMARY KEY, name text, email text, phone text, room text, folio_stay_id uuid, status text, check_in text);
CREATE TABLE reservations (id text PRIMARY KEY, guest_name text, guest_email text, guest_phone text, room_id bigint REFERENCES rooms(id), status text);
CREATE TABLE guest_preferences (id text PRIMARY KEY, guest_id uuid REFERENCES guests(id) ON DELETE CASCADE);
CREATE TABLE guest_profiles (guest_key text PRIMARY KEY);
CREATE TABLE guest_notes (id text PRIMARY KEY, guest_key text);
CREATE TABLE invoices (id text PRIMARY KEY, guest_id uuid REFERENCES guests(id) ON DELETE SET NULL, guest_name text, check_in_date text, room_number text);
CREATE TABLE invoice_items (id text PRIMARY KEY, invoice_id text REFERENCES invoices(id));
CREATE TABLE checkin_records (id text PRIMARY KEY, reservation_id text, guest_email text, guest_phone text);
CREATE TABLE checkout_settlements (id text PRIMARY KEY, guest_id uuid, reservation_id text, stay_id uuid);
CREATE TABLE payments (id text PRIMARY KEY, source_table text, source_id text);
CREATE TABLE gl_journals (id text PRIMARY KEY, source_table text, source_id text, reversal_of text UNIQUE REFERENCES gl_journals(id), approval_id text);
CREATE TABLE gl_lines (id text PRIMARY KEY, journal_id text REFERENCES gl_journals(id));
CREATE TABLE bank_statement_lines (id text PRIMARY KEY, payment_id text REFERENCES payments(id));
CREATE TABLE audit_log (id text PRIMARY KEY, table_name text, row_id text);
CREATE TABLE red_flags (id text PRIMARY KEY, table_name text, row_id text);
CREATE TABLE red_flag_alerts (id text PRIMARY KEY, flag_id text REFERENCES red_flags(id));
CREATE TABLE lifecycle_sms_events (id text PRIMARY KEY, source text, source_id text);
CREATE TABLE sms_logs (id text PRIMARY KEY, phone text);
CREATE TABLE notifications (id text PRIMARY KEY, data jsonb);
INSERT INTO rooms VALUES (201, 'Target', 'Occupied', now(), 201), (202, 'Other', 'Occupied', now(), 202);
INSERT INTO guests VALUES ('${guestId}', 'Target', 'target@example.invalid', '0241234567', '201', '${guestId}', 'Checked In', '2026-12-12'),
  ('10000000-0000-0000-0000-000000000002', 'Target earlier stay', 'TARGET@example.invalid', '', null, null, 'Checked Out', '2026-12-10'),
  ('20000000-0000-0000-0000-000000000001', 'Target', 'other@example.invalid', '0247654321', '202', null, 'Checked In', '2026-12-12');
INSERT INTO reservations VALUES ('booking', 'Target', 'target@example.invalid', '', 201, 'Checked In'),
  ('other-booking', 'Other', 'other@example.invalid', '', 202, 'Checked In');
INSERT INTO guest_preferences VALUES ('preference', '${guestId}');
INSERT INTO guest_profiles VALUES ('p:233241234567'), ('e:target@example.invalid'), ('e:other@example.invalid');
INSERT INTO guest_notes VALUES ('note', 'e:target@example.invalid');
INSERT INTO invoices VALUES ('invoice', '${guestId}', 'Target', '2026-12-12', '201'), ('legacy', null, 'Target', '2026-12-12', '201');
INSERT INTO invoice_items VALUES ('item', 'invoice');
INSERT INTO checkin_records VALUES ('checkin', 'booking', null, null);
INSERT INTO checkout_settlements VALUES ('settlement', '${guestId}', 'booking', '${guestId}');
INSERT INTO payments VALUES ('payment', 'checkout_settlements', 'settlement');
INSERT INTO gl_journals VALUES ('journal', 'payments', 'payment', null, null), ('reversal', null, null, 'journal', null);
INSERT INTO gl_lines VALUES ('debit', 'journal'), ('credit', 'journal'), ('reversed-debit', 'reversal'), ('reversed-credit', 'reversal');
INSERT INTO bank_statement_lines VALUES ('bank-line', 'payment');
INSERT INTO audit_log VALUES ('audit', 'guests', '${guestId}'), ('invoice-audit', 'invoices', 'invoice'), ('other-audit', 'guests', '20000000-0000-0000-0000-000000000001');
INSERT INTO red_flags VALUES ('flag', 'guests', '${guestId}');
INSERT INTO red_flag_alerts VALUES ('alert', 'flag');
INSERT INTO lifecycle_sms_events VALUES ('event', 'reservation', 'booking');
INSERT INTO sms_logs VALUES ('sms', '+233241234567');
INSERT INTO notifications VALUES ('notice', jsonb_build_object('guest_id', '${guestId}'));
CREATE FUNCTION protect_records() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'Protected record'; END $$;
CREATE TRIGGER protect_audit BEFORE DELETE ON audit_log FOR EACH ROW EXECUTE FUNCTION protect_records();
CREATE TRIGGER protect_journal BEFORE DELETE ON gl_journals FOR EACH ROW EXECUTE FUNCTION protect_records();
CREATE FUNCTION log_guest_delete() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
  INSERT INTO audit_log VALUES ('deleted-' || OLD.id::text, 'guests', OLD.id::text); RETURN OLD;
END $$;
CREATE TRIGGER audit_guest_delete AFTER DELETE ON guests FOR EACH ROW EXECUTE FUNCTION log_guest_delete();
`;

test('permanent guest deletion in PostgreSQL', async (t) => {
  const db = new PGlite();
  try {
    await db.exec(fixture);
    await db.exec(migration);
    await db.exec(scopeMigration);
    const count = async (table) => Number((await db.query(`SELECT count(*) AS total FROM ${table}`)).rows[0].total);
    await t.test('rejects unauthenticated and non-admin callers', async () => {
      await assert.rejects(db.query('SELECT permanently_delete_guest($1)', [guestId]), /administrator/);
      await db.exec(`SET test.uid = '${guestId}'; SET test.active = 'yes'; SET test.admin = 'no';`);
      await assert.rejects(db.query('SELECT permanently_delete_guest($1)', [guestId]), /administrator/);
      assert.equal(await count('guests'), 3);
    });
    await db.exec("SET test.admin = 'yes';");
    await t.test('rolls back every deletion when an unsupported dependency prevents completion', async () => {
      await db.exec(`CREATE TABLE unsupported_child (guest_id uuid REFERENCES guests(id), sequence int, PRIMARY KEY (guest_id, sequence));
        INSERT INTO unsupported_child VALUES ('${guestId}', 1);`);
      await assert.rejects(db.query('SELECT permanently_delete_guest($1)', [guestId]), /No records have been deleted/);
      assert.equal(await count('guests'), 3);
      assert.equal(await count('invoices'), 2);
      assert.equal(await count('payments'), 1);
      assert.equal((await db.query("SELECT tgenabled FROM pg_trigger WHERE tgname = 'protect_audit'")).rows[0].tgenabled, 'O');
      await db.exec('DROP TABLE unsupported_child;');
    });
    await t.test('erases only the selected guest and its own records', async () => {
      const result = (await db.query('SELECT permanently_delete_guest($1) AS result', [guestId])).rows[0].result;
      assert.equal(result.success, true);
      assert.deepEqual(result.deleted_guest_ids, [guestId]);
      for (const table of ['guest_preferences', 'invoices', 'invoice_items', 'checkin_records',
        'checkout_settlements', 'payments', 'gl_journals', 'gl_lines', 'bank_statement_lines', 'red_flags',
        'red_flag_alerts', 'lifecycle_sms_events', 'sms_logs', 'notifications']) assert.equal(await count(table), 0, table);
      assert.equal(await count('guests'), 2); // the other guest and the earlier stay that only shares an email
      assert.equal(await count('guest_profiles'), 2); // the shared e-mail profile is kept for the earlier stay
      assert.equal(await count('guest_notes'), 1);
      for (const table of ['reservations', 'audit_log']) assert.equal(await count(table), 1, table);
      assert.equal((await db.query('SELECT status FROM rooms WHERE id = 201')).rows[0].status, 'Available');
      assert.equal((await db.query('SELECT status FROM rooms WHERE id = 202')).rows[0].status, 'Occupied');
      assert.equal((await db.query("SELECT tgenabled FROM pg_trigger WHERE tgname = 'audit_guest_delete'")).rows[0].tgenabled, 'O');
      await assert.rejects(db.exec('DELETE FROM audit_log'), /Protected record/);
    });
    await t.test('removes name-only profiles and reservations for guests without contact details', async () => {
      await db.exec(`INSERT INTO guests VALUES ('${guestId}', 'Ama Mensah', '', '', '201', null, 'Checked Out', '2026-12-12');
        INSERT INTO guest_profiles VALUES ('n:ama mensah');
        INSERT INTO guest_notes VALUES ('name-note', 'n:ama mensah');
        INSERT INTO reservations VALUES ('name-booking', 'Mensah Ama', '', '', 201, 'Reserved');`);
      await db.query('SELECT permanently_delete_guest($1)', [guestId]);
      assert.equal(await count('guests'), 2);
      assert.equal(await count('reservations'), 1);
      assert.equal(await count('guest_profiles'), 2);
      assert.equal(await count('guest_notes'), 1);
    });
  } finally {
    await db.close();
  }
});
