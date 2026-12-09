# Yeguaa Hotel Management System

Hotel management for **Yeguaa Hotel**: rooms, reservations & check-in/out, guests, billing & invoices, restaurant/bar, supermarket, pool, inventory, staff & attendance, tasks, reports, SMS/email communication and role-based access control.

This is a port of the Nhyiraba HMS to **Next.js (App Router) + Node.js route handlers + Supabase**. The business logic (contexts, services, Postgres schema, RLS/authorization rules) is carried over unchanged from that system.

## Stack

| Layer | What |
| --- | --- |
| UI | Next.js 15 / React 19, Tailwind CSS 3. Every screen is a client component loaded with `ssr: false` (the original app is an SPA that talks to Supabase from the browser). |
| API | Next.js route handlers in `src/app/api/**` (Node runtime): SMS (Arkesel), approval e-mail, admin user actions, rooms/reservations REST. Server logic lives in `src/server/**`. |
| Database / Auth | Supabase Postgres + Auth. Schema, RLS and role guards in `supabase/migrations/**`. |

`react-router-dom` imports in the ported UI are mapped onto `next/navigation` by `src/lib/router-compat.jsx`, so components did not need rewriting.

## Getting started

```bash
npm install
cp .env.example .env.local      # fill in Supabase + (optional) SMS / e-mail keys
npm run dev                     # http://localhost:3000
```

### Supabase

1. Create a Supabase project and put its URL / anon key / service-role key in `.env.local`.
2. Apply the schema: either paste `supabase/yeguaa_full_setup.sql` into the Supabase SQL Editor and Run, or `supabase link --project-ref <ref> && supabase db push`. (Regenerate the single file after editing migrations: see the header of that file.)
3. Create the admin: in Authentication > Users add `yeguaainternationalhotel@gmail.com` (Auto Confirm), then run `supabase/admin/create_admin_user.sql` in the SQL Editor.
4. Add Yeguaa's rooms to the `rooms` table (the Nhyiraba room list and price-change migration were intentionally **not** carried over).

`SUPABASE_SERVICE_KEY` is server-only: never prefix it with `NEXT_PUBLIC_`.

### Scripts

- `npm run dev` / `build` / `start`
- `npm run test:server` – authorization, admin-user, SMS and alert-dispatch tests (Node test runner)
- Database tests (need a throw-away Postgres with a mock `auth` schema; they load `supabase/yeguaa_full_setup.sql` first): `supabase/tests/controls.test.sql`, `finance.test.sql`, `authorization.test.sql`. Each prints `ok …` lines and stops at the first `FAIL`.

## Routes

Public: `/`, `/landing`, `/login`, `/request-access`, `/forgot-password`, `/reset-password`, `/pool-checkin`.
Protected (permission-checked by `ProtectedRoute`): `/dashboard`, `/rooms`, `/reservations`, `/operations`, `/guests`, `/guest-profiles`, `/communications`, `/billing`, `/revenue`, `/reports`, `/restaurant`, `/supermarket`, `/pool`, `/inventory`, `/services`, `/tasks`, `/staff`, `/time-attendance`, `/settings`, `/profile`, `/change-password`, `/admin/access-control`, `/manager/access-control`, `/controls`, `/owner`, `/accounting`, `/cash`, `/reconciliation`, `/procurement`, `/recipes`.

## Controls and finance (from the Ecstasy Technologies proposal)

Migrations `20261101`–`20261105` (all included in `yeguaa_full_setup.sql`):

| Area | What it does |
| --- | --- |
| Controls (`/controls`) | Audit trail nobody can edit, approval requests (a different manager must approve), red flags with 20+ detection rules, and alert recipients. |
| Ledger (`/accounting`) | Double-entry ledger fed automatically by payments, deposits, check-outs, stock use and supplier invoices. Trial balance, profit & loss, balance sheet, manual journals (reason + approval), reversals, month close. |
| Cash (`/cash`) | Blind daily cash-up per cashier, petty-cash floats with numbered vouchers and shift counts, expenses that need a receipt and respect budgets. |
| Reconciliation (`/reconciliation`) | Import a bank or mobile-money statement (CSV) and match it to recorded payments; unmatched money either way is flagged. |
| Procurement (`/procurement`) | Purchase orders approved by a second person, goods receipts (the only way stock rises), supplier invoices matched to order and receipt, stock counts. |
| Recipes (`/recipes`) | Cost per portion and food-cost %; ordering a dish deducts its ingredients and posts cost of sales. |
| Check-out | A guest cannot be checked out until a settlement exists. The server recomputes the bill; an unpaid balance needs an approved request. |
| Owner (`/owner`) | One phone-sized page: sales, profit, occupancy, food cost, receivables, cash-up differences, stock, open red flags. |
| Alerts | New red flags go once to each recipient by SMS (Arkesel) or email. `vercel.json` runs the check every morning (07:00 UTC) on `/api/alerts/dispatch`. |

Set these on the server to turn alerts on: `SUPABASE_SERVICE_ROLE_KEY`, `CRON_SECRET` (Vercel Cron sends it automatically as `Authorization: Bearer …`), `ARKESEL_API_KEY` and/or `EMAIL_USER` + `EMAIL_PASSWORD`. Then add recipients under Control Centre > Alerts.

After running the SQL, a one-time setup is needed: create the bank / mobile-money accounts (Reconciliation), set up petty-cash floats (Cash), have the accountant review the chart of accounts, and give the accountant the `accountant` role (set it in `user_profiles.role`; the Access Control screen does not offer it yet).

Known gaps: pool tickets/headcount are not built; the supermarket is outside the ledger; backups, session lock and failed-login alerts are not built; mobile-money payments taken in the restaurant and pool screens carry no transaction reference unless the cashier records one through `record_payment`.

## Still to do for Yeguaa

- Replace placeholder logos in `public/` and the hero photos (`public/hero1.jpg`, `public/1.jpg`, `src/assets/hero.jpg` are still Nhyiraba's).
- Set real hotel contact details (address, phone, e-mail, website) in the `HOTEL_CONFIG` blocks of `src/components/Reports.js`, `EnhancedReports*.js`, `BoardLevelReport.js`, and `HOTEL_NAME` / `CHECKOUT_TIME` env vars.
- Offline mode (service worker + local write queue) from the original is **not** ported; `src/offline/*` are no-op stubs so call sites keep working.
- Unit tests for the UI layer were not carried over (server tests were).
