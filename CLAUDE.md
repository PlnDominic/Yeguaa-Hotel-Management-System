# Yeguaa Hotel Management System

Next.js 15 (App Router, React 19, Tailwind 3) front end and route handlers, on Supabase Postgres + Auth. Deployed on Vercel from `main`, so every push to `main` goes to production.

- Screens: `src/app/**` (client components, `ssr: false`), shared UI in `src/components/**`, data access in `src/services/**` and `src/context/**`.
- Server code: route handlers in `src/app/api/**`, logic in `src/server/**`. `SUPABASE_SERVICE_KEY` is server only.
- Database: `supabase/migrations/*.sql`, applied in file-name order. Business rules, RLS and role checks live in SQL functions and triggers, not in the UI.
- README.md documents each module's rules and the migration that added them. Read the relevant section before changing a module.

## Commands

- `npm run check`: lint, unit and database tests, then build. Run it before you say work is done.
- `npm test`: server tests (`src/server/__tests__`) and PGlite database tests (`supabase/tests/*.test.cjs`).
- `npm run test:sql`: every `supabase/tests/*.test.sql` on a throwaway local PostgreSQL (needs `psql`, `createdb`, and `PG*` variables for a local server). See the header of `supabase/tests/run-sql-tests.sh`.
- `npm run lint`, `npm run build` (the build needs `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_ANON_KEY`; placeholders are fine).

A Stop hook (`.claude/hooks/stop-checks.mjs`) runs these checks when you finish with uncommitted changes, and CI (`.github/workflows/ci.yml`) runs all of them on every push and pull request.

## Database changes

- Add a new dated file in `supabase/migrations/` (e.g. `20261233_short_name.sql`). Never edit a migration that is already in `main`: the hosted database already ran it.
- Migrations are applied to the hosted project by hand in the Supabase SQL Editor. Do not run `supabase db push` or apply SQL to the hosted project; say which file needs running instead.
- Write migrations to be safe to re-run (`CREATE OR REPLACE`, `IF NOT EXISTS`, `DROP POLICY IF EXISTS`).
- Functions that change money or stock are `SECURITY DEFINER SET search_path = ''` and check the caller's role first (`app_is_admin()`, `app_is_manager()`, `app_is_finance()`, `app_notification_scope(...)`). Follow the existing pattern.
- Add a SQL test for every new rule: `supabase/tests/<name>.test.sql`, run against the full migration set. Act as a staff member by setting `request.jwt.claims` (with a `session_id` that exists in `auth.sessions`) and `SET ROLE authenticated`; see `guest_journey.test.sql`.
- Department names are matched through `app_notification_department()`, so use the app's own labels (`Front Desk`, `Food & Beverage`, `Kitchen`, `Housekeeping`, `Maintenance`, `Accounting`, `Management`). `Front Office`, for example, does not count as Front Desk.

## Tests to keep passing

- `supabase/tests/guest_journey.test.sql` is the end-to-end acceptance test: booking, deposit, check-in, room-service order through the kitchen, check-out settlement, balanced ledger. Any change to reservations, check-in, orders, kitchen or checkout must keep it green.
- `KNOWN_STALE` and `KNOWN_FAILING` in `run-sql-tests.sh` list SQL tests that do not pass today and why. Fix a test rather than adding to these lists.

## Conventions

- Money is `NUMERIC` rounded to 2 places; amounts shown to users are GH₵.

Before any launch or release, run through [SECURITY-CHECKLIST.md](SECURITY-CHECKLIST.md) and tick each item only after checking it in this project.
