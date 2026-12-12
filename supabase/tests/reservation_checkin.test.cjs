const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');

const migration = readFileSync(join(__dirname, '../migrations/20261120_reservation_checkin.sql'), 'utf8');
const reservation = '10000000-0000-0000-0000-000000000001';
const setup = `
CREATE ROLE anon; CREATE ROLE authenticated;
CREATE FUNCTION public.app_notification_scope(text,text[]) RETURNS boolean LANGUAGE sql AS $$ SELECT current_setting('test.access',true)='yes' $$;
CREATE TABLE rooms (id bigint PRIMARY KEY, status text, housekeeping_status text, guest text, updated_at timestamptz);
CREATE TABLE reservations (id uuid PRIMARY KEY, room_id bigint, guest_name text, guest_email text, guest_phone text, check_out_date timestamptz, special_requests text, status text, updated_at timestamptz);
CREATE TABLE guests (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), name text, email text, phone text, room text, check_in timestamptz, check_out timestamptz, status text, first_name text, last_name text, address text, created_at timestamptz DEFAULT now());
INSERT INTO rooms VALUES (223,'Reserved','Clean',NULL,now());
INSERT INTO reservations VALUES ('${reservation}',223,'Dominic Guest','guest@example.invalid','0241234567',now()+interval '2 days',NULL,'Reserved',now());
`;

test('check-in is authorized and atomic', async () => {
  const db = new PGlite();
  try {
    await db.exec(setup);
    await db.exec(migration);
    const run = () => db.query('SELECT check_in_reservation($1) AS result', [reservation]);
    await assert.rejects(run(), /access is required/);
    await db.exec("SET test.access = 'yes'; UPDATE rooms SET housekeeping_status='Dirty';");
    await assert.rejects(run(), /not ready/);
    assert.equal(Number((await db.query('SELECT count(*) AS count FROM guests')).rows[0].count), 0);
    await db.exec("UPDATE rooms SET housekeeping_status='Clean';");
    const result = (await run()).rows[0].result;
    assert.equal(result.reservation_id, reservation);
    assert.ok(result.guest_id);
    assert.equal((await db.query('SELECT status FROM reservations')).rows[0].status, 'Checked In');
    assert.equal((await db.query('SELECT status FROM rooms')).rows[0].status, 'Occupied');
    await assert.rejects(run(), /no longer be checked in/);
    assert.equal(Number((await db.query('SELECT count(*) AS count FROM guests')).rows[0].count), 1);
  } finally { await db.close(); }
});

test('a matching guest left by the earlier failed check-in is reused', async () => {
  const db = new PGlite();
  try {
    await db.exec(setup);
    await db.exec(migration);
    await db.exec("SET test.access = 'yes'; INSERT INTO guests(name,email,phone,room,status) VALUES ('Dominic Guest','guest@example.invalid','0241234567','223','Checked In');");
    await db.query('SELECT check_in_reservation($1)', [reservation]);
    assert.equal(Number((await db.query('SELECT count(*) AS count FROM guests')).rows[0].count), 1);
  } finally { await db.close(); }
});
