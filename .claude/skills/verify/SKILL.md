---
name: verify
description: Start the Yeguaa HMS and check a change end to end. Use before saying work is done, and when asked to run, test or verify the app.
---

# Verify Yeguaa HMS

Next.js 15 app on Supabase. Node 22 in CI. Read `CLAUDE.md` first for the database and test rules.

## 1. Install and configure

```bash
npm ci
cp .env.example .env.local   # fill in values by hand; never print or commit them
```

Environment variables (names only; `.env.example` is the reference):

| Name | Needed for |
| --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY` | the whole app (placeholders are enough to build) |
| `SUPABASE_SERVICE_KEY` | staff accounts, password resets, alerts, monthly report (server only) |
| `FRONTEND_URL`, `HOTEL_NAME`, `CHECKOUT_TIME` | links and wording in messages |
| `EMAIL_SERVICE`, `EMAIL_USER`, `EMAIL_PASSWORD`, `REPORT_RECIPIENTS`, `HOTEL_NOTIFICATION_EMAIL` | email |
| `ARKESEL_API_KEY`, `ARKESEL_SENDER_ID`, `BULK_SMS_DAILY_LIMIT` | SMS |
| `CRON_SECRET` | scheduled jobs in `vercel.json` |

## 2. Automated checks

```bash
npm run lint
npm test              # server tests and PGlite database tests, no database server needed
npm run test:sql      # every *.test.sql against all migrations, needs local PostgreSQL 16
NEXT_PUBLIC_SUPABASE_URL=https://placeholder.supabase.co NEXT_PUBLIC_SUPABASE_ANON_KEY=placeholder npm run build
```

`npm run check` runs lint, `npm test` and the build. It does **not** run the SQL tests, so run
`npm run test:sql` whenever anything under `supabase/` or a database call changed.

A throwaway PostgreSQL for the SQL tests (do not run as root):

```bash
PGBIN=/usr/lib/postgresql/16/bin
$PGBIN/initdb -D /tmp/yeguaa-pg -A trust -U postgres
$PGBIN/pg_ctl -D /tmp/yeguaa-pg -o "-p 5433 -k /tmp -c listen_addresses=localhost" -l /tmp/yeguaa-pg.log start
PGHOST=localhost PGPORT=5433 PGUSER=postgres npm run test:sql            # or: npm run test:sql -- kitchen guest_journey
$PGBIN/pg_ctl -D /tmp/yeguaa-pg stop
```

Skipped and expected-failure tests are listed with reasons in `supabase/tests/run-sql-tests.sh`.
`supabase/tests/guest_journey.test.sql` (booking to check-out) must stay green.

## 3. Check it in a browser

Use a **staging** Supabase project. Never point local work at the hotel's live project.

Staging setup: apply every file in `supabase/migrations/` in file-name order, then create a test
admin (see README, "Getting started"). Note that `supabase/yeguaa_full_setup.sql` stops at
`20261117` and is not enough on its own until it is regenerated.

```bash
npm run dev            # http://localhost:3000
```

With placeholder or no Supabase values, expect only the public pages (`/landing`, `/login`) to be usable.

Check, signed in as a test user:

1. The screen you changed, on desktop width and on a phone width (about 390 px), in dark and light theme.
2. The browser console has no errors and no Content Security Policy messages.
3. The same screen as a lower role (for example front desk or waiter): hidden pages stay hidden and refused actions show a message.
4. If you changed stays or money: book, take a deposit, check in, order to the room, check out, and confirm the folio and the ledger agree.
5. If you changed offline behaviour: run `npm run build && npm start` (the service worker is for production builds), load the screen online, go offline in DevTools, make the change, reconnect and check "need attention" is empty.

Do not send real SMS or email while testing: leave the Arkesel and email variables empty.

## 4. Report

Say which commands you ran and their results, which screens you opened, and what you could not check.
Name any new migration file that has to be run by hand in the Supabase SQL Editor.
