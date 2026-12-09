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
- `npm run test:server` – authorization, admin-user and SMS handler tests (Node test runner)

## Routes

Public: `/`, `/landing`, `/login`, `/request-access`, `/forgot-password`, `/reset-password`, `/pool-checkin`.
Protected (permission-checked by `ProtectedRoute`): `/dashboard`, `/rooms`, `/reservations`, `/operations`, `/guests`, `/guest-profiles`, `/communications`, `/billing`, `/revenue`, `/reports`, `/restaurant`, `/supermarket`, `/pool`, `/inventory`, `/services`, `/tasks`, `/staff`, `/time-attendance`, `/settings`, `/profile`, `/change-password`, `/admin/access-control`, `/manager/access-control`.

## Still to do for Yeguaa

- Replace placeholder logos in `public/` and the hero photos (`public/hero1.jpg`, `public/1.jpg`, `src/assets/hero.jpg` are still Nhyiraba's).
- Set real hotel contact details (address, phone, e-mail, website) in the `HOTEL_CONFIG` blocks of `src/components/Reports.js`, `EnhancedReports*.js`, `BoardLevelReport.js`, and `HOTEL_NAME` / `CHECKOUT_TIME` env vars.
- Offline mode (service worker + local write queue) from the original is **not** ported; `src/offline/*` are no-op stubs so call sites keep working.
- Unit tests for the UI layer were not carried over (server tests were).
