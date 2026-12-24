# Yeguaa HMS: design

Written from the code on 24th December 2026. Module-by-module rules are in `README.md`; working rules in `CLAUDE.md`.

## Architecture

```
Browser (Next.js 15, React 19, client-only screens, service worker, IndexedDB queue)
   |-- supabase-js --> Supabase Auth, Postgres (RLS, triggers, RPC), Storage, Realtime
   |-- /api/* -----> Next.js route handlers on Vercel (Node) --> Supabase (service key), Arkesel SMS, email
Vercel cron --> /api/alerts/dispatch (daily), /api/reports/monthly-board (monthly)
```

- **The database is the application's core.** The browser talks to Postgres directly, so role checks,
  money rules and stock rules live in SQL (`supabase/migrations`). A route handler is used only when a
  secret is needed (service key, SMS, email), for login, or for cron.
- **Screens** are in `src/app/**` and load their view with `ssr: false`. Views are in `src/components/**`,
  data access in `src/services/**` and `src/context/**`.
- **Routing:** the screens were ported from a single-page app; `react-router-dom` imports map onto
  `next/navigation` through `src/lib/router-compat.jsx`.
- **Offline:** `public/service-worker.js` caches screens; `src/offline/**` keeps reads and queues writes.
  `src/offline/config.js` is the single list of what may never happen offline.

## Data model (main groups)

- People: `user_profiles` (role, department), `user_permissions`, `user_page_permissions`, `staff`, `staff_hr`.
- Stays: `rooms`, `room_rates`, `reservations`, `guests`, `guest_profiles`, check-in records, checkout settlements.
- Money: `invoices`, `invoice_receipts`, `reservation_deposits`, `receivables`, ledger accounts and journals, cash-ups, bank statement lines.
- Restaurant: menu items and categories, `restaurant_orders` and items, waiter day closes.
- Stock: inventory items, transactions, requisitions, purchase orders, goods receipts, supplier invoices, recipes.
- Oversight: audit log, approval requests, red flags, SMS logs.

Money is `NUMERIC` with 2 decimal places. Sensitive operations are database functions (`SECURITY DEFINER`)
that check the caller's role. Changes are additive dated migrations, applied by hand in the Supabase SQL Editor.

## Roles and access

Three layers that must agree: navigation and route guard (`src/components/ProtectedRoute.js`,
`src/lib/pageCatalog.js`), API checks (`src/server/auth.js`), and database policies and functions.
The database is the one that counts.

## UI conventions

- Tailwind 3 with `darkMode: 'class'`; dark is black, light is white. Both themes must work.
- Brand red is `#FA243C` (`orange-500` in the Tailwind config). `blue`, `indigo`, `gray` and `slate` are remapped to neutral greys.
- `src/styles/apple.css` loads last and sets the look: system font, 14 px body, soft rounded cards, hairline rules, pill buttons.
- Pages use `PageShell` or `DashboardLayout`; reuse `src/components/ui/**` before writing new controls.
- Tables must stay usable on phones (`MobileTables`).
- Feedback is by toast; `react-hot-toast` is the one mounted at the root.
- Printed and PDF documents carry the hotel wordmark (`src/lib/hotelBrand.js`).

## Decisions to keep

- No rule only in the UI.
- Never edit a migration already on `main`.
- Server secrets never get a `NEXT_PUBLIC_` name.
- A new deploy asks staff to reload; it never swaps code under an open form.

## Open questions

- Several migration files share a date prefix (for example `20251103`), and the Supabase CLI expects unique
  versions. Should the hand-run SQL Editor stay the only supported way to apply them?
- `supabase/yeguaa_full_setup.sql` is behind the migrations folder. Regenerate it or remove it?
