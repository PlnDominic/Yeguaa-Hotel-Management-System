# Yeguaa Hotel Management System

Hotel management for **Yeguaa Hotel**: rooms, reservations & check-in/out, guests, billing & invoices, restaurant/bar, pool, inventory, staff & attendance, tasks, reports, SMS/email communication and role-based access control.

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

## Offline mode

After one online visit the app opens and works without a connection (front desk Wi-Fi drops, power cuts):

- **Pages**: `public/service-worker.js` saves every screen and its code on first load. A new deploy shows an "A new version is ready" chip; nothing is swapped under a half-finished form until staff tap Reload.
- **Data**: every successful Supabase read is kept in IndexedDB per signed-in user (`src/offline`), so pages show the last synced data. It is cleared on log out.
- **Sign-in**: a session that was already signed in on the device is restored offline. A first sign-in or password change always needs a connection.
- **Saving every screen**: once signed in and online, the app quietly asks the service worker to download every screen's code in the background (at most once a day, nothing is opened or shown), and keeps today's check-out bills. A screen's data is saved the first time you open it online; a page opened with different filters still shows the newest saved copy of the same table, filtered on the device.
- **Changes made offline**: every table and server function can be used offline except the ones in `OFFLINE_DENY_TABLES` / `NEVER_OFFLINE_RPC` (`src/offline/config.js`: users and permissions, approvals, raw SQL, payroll approval and payment, reopening closed days or periods, permanent guest deletion, broadcast notifications). That covers sales, reservations, check-in and check-out, deposits, kitchen status, stock counts and transfers, cash-ups, payroll, invoices and the rest. Each change is saved on the device and uploaded in order when the connection returns. Screens show queued changes straight away (`src/offline/overlay.js`; for server calls, `src/offline/rpc.js` says what to show: a checked-in booking, a settled room, a kitchen status). New rows get their id on the device and sales keep the time they were made. Bar menu cards keep counting stock down.
- **The server decides on upload.** Day closed, room overlap, stock, permissions, who may approve and the rest are all checked again; anything it refuses appears under "need attention" with Retry / Discard. For money this means a payment or settlement taken offline is confirmed only when it uploads, so check the "need attention" list after reconnecting. Approvals (second person signs off) and user/permission changes cannot be made offline.
- **Reports** (folios, reports, queues, dashboards) show the last result saved on the device for the same arguments; one never opened on this device says so.
- If the connection drops after the server received a request but before the reply, the same request may be uploaded again later (sales and rows are protected by their ids; a repeated deposit would not be), so review the receipts after a flaky-network day.

### Security upgrade for existing installations

- Apply migrations 20261109 through 20261114 in order. For databases that already have the November 8 alert-dispatch migration, the SQL Editor bundle is [yeguaa_security_upgrade.sql](supabase/yeguaa_security_upgrade.sql). For a fresh database use the full setup above.
- In hosted Supabase Auth, disable public user sign-ups. Review existing staff profiles against the approved staff roster, since historical rows do not identify how they were created. Confirm the deployed GoTrue version supports password changes that update the recovery token and password together.
- Deploy the app after the database changes. Redeploy the legacy approval-email Edge function so it returns HTTP 410, or remove it from the hosted project. The administrator-only Next.js approval email route handles setup links.
- At checkout, front-desk staff enter the payment and request manager confirmation when required. For an unpaid balance, request an approval from the checkout folio. Noncash payments require the provider reference. Pool QR check-ins appear as requests until a staff member records the visit and payment.
- **Discounts and complimentary** (`20261237_discounts_complimentary.sql`): at the bar and order screens, staff can take a percentage or amount off an order, or make it complimentary, but must give a reason (5+ characters). `restaurant_orders` keeps `gross_amount`, `discount_amount`, `is_complimentary`, `adjustment_reason` and `adjusted_by` (set by the database); `total_amount` stays what the guest pays, so payments and the ledger need no change, and a complimentary order posts no payment. Editing the items of an adjusted order keeps the discount; only a manager can change the discount itself. Pool rates: Standard GH₵30, Child and Female GH₵25, Complimentary GH₵0 with a reason in Notes (complimentary entries already show in the red-flag alerts).

### Posting to rooms

Charges can only be posted to a room with a checked-in guest. Apply `supabase/migrations/20261124_room_posting_checked_in_only.sql`.

- **Database**: a room-service/bar order to a room, or a request for a *priced* service, is refused unless a guest (or reservation) in that room is `Checked In`. Free requests (housekeeping, a vacant room being cleaned) are unrestricted. Only creating or moving a charge is checked, so an order already on the room can still be completed, paid or cancelled after the guest leaves.
- **Screens**: the bar's Room charge list is fetched again every time it is chosen and when the window regains focus (`useCheckedInGuests`); the Service request form picks the room from checked-in guests, with "Another room (no charge)" for free requests. Test: `supabase/tests/room_posting.test.sql`.

### Taxes and levies

Prices are **tax-inclusive**. Apply `supabase/migrations/20261122_tax_components.sql`, then set the rates under Accounting > Taxes & levies (managers edit, accountants read).

- **Components**: VAT 15%, NHIL 2.5%, GETFund 2.5%, Tourism levy 1% (21% together). Net = price / 1.21; each component = net x its rate, rounded to the pesewa, with the net taking the remainder.
- **Charged on**: rooms, restaurant and bar by default; pool, services and deposits are not taxed unless switched on.
- **Ledger**: each component posts to its own payable account (2110 VAT, 2120 NHIL, 2130 GETFund, 2140 Tourism). The Taxes & levies tab shows what is owed to each authority for any period, less refunds. Changing rates affects new receipts only.
- **Room stays**: `20261123_tax_on_stays.sql` splits the tax when a stay is settled at check-out (room charge and late fee as rooms; each extra by its source: restaurant, bar, pool or other service). Before this, the whole room bill posted to 4000 with no tax set aside.
- **Documents**: the bar receipt, invoice (Billing and the invoice screen) and check-out receipt/folio show the net and each tax, and who issued them (`src/utils/tax.js`, the same arithmetic as the database function `tax_split`). Tests: `npm run test:server`, `supabase/tests/tax_components.test.sql`, `supabase/tests/tax_on_stays.test.sql`.

### Page permissions (Access Control)

Administrators can set, per staff member, which pages they can open and whether they can **view, create, edit and delete** on each (Access Control > Users > Edit > *Page access*). Apply `supabase/migrations/20261121_page_permissions.sql` before deploying; until someone is customised nothing changes for anyone.

- **Model**: administrators and managers always have full access. Everyone else follows the role/department defaults until an administrator saves a per-page override (`user_page_permissions`). A saved page row replaces the default for that page. Actions imply View. "Use role & department defaults" removes the overrides.
- **Enforcement**: the database adds RESTRICTIVE insert/update/delete policies on each page's tables (`app_page_allows(page, action)`), so a customised user is refused even if they call the API directly. View is enforced in the database for single-page tables (recipes, supplier invoices) and in `/api/rooms` and `/api/reservations`; elsewhere View hides the page (navigation and route guard) because several pages share tables. Saving goes through `/api/admin/users/page-permissions` (administrators only, validated against `src/lib/pageCatalog.js`).
- **UI**: the sidebar, route guard and the Add/Edit/Delete buttons on Reservations, Guests, Tasks, Services, Staff, Billing, Inventory and Pool use `usePermission().can(page, action)`. A change takes effect the next time that person signs in or refreshes.
- **Caveat**: a customised user who lacks a page can still be refused by a cross-page write (for example posting a bar order to an invoice without Billing > Edit). Grant the pages their workflow touches.
- Tests: `npm run test:server` (catalog, save API, server check) and `supabase/tests/page_permissions.test.sql`.

### Scripts

- `npm run dev` / `build` / `start`
- `npm run check` – lint, all Node tests, then the production build (what CI and the Claude Code Stop hook run)
- `npm test` – server tests (`src/server/__tests__`) and the PGlite database tests (`supabase/tests/*.test.cjs`, no database needed)
- `npm run test:sql` – every `supabase/tests/*.test.sql` against all migrations on a throwaway local PostgreSQL. It builds a template from `supabase/tests/mock_supabase.sql` (a small stand-in for Supabase Auth and Storage) plus `supabase/migrations/*.sql`, runs each test in a fresh copy and refuses any non-local server. Point it at a local server with `PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD`. Tests written for an older schema are listed in `KNOWN_STALE` in `supabase/tests/run-sql-tests.sh`, with the reason.
- `supabase/tests/guest_journey.test.sql` – acceptance test of one stay end to end: booking and deposit, check-in, a room-service order through the kitchen, check-out settlement and a balanced ledger, each step as the staff member who does it.

### Claude Code setup

`CLAUDE.md` holds the project instructions. `.claude/settings.json` blocks reading or editing `.env` files and keys, force pushes, hard resets, `supabase db push` and production deploys; asks before any `git push` or edits to CI, hooks and test tooling; turns on the Bash sandbox; and adds a Stop hook (`.claude/hooks/stop-checks.mjs`) that runs lint, tests and the build before Claude finishes with uncommitted changes. Personal overrides go in `.claude/settings.local.json` and `CLAUDE.local.md`, which are ignored by git.

## Routes

Public: `/`, `/landing`, `/login`, `/request-access`, `/forgot-password`, `/reset-password`, `/pool-checkin`.
Protected (permission-checked by `ProtectedRoute`): `/dashboard`, `/rooms`, `/reservations`, `/operations`, `/guests`, `/guest-profiles`, `/communications`, `/billing`, `/revenue`, `/reports`, `/restaurant`, `/pool`, `/inventory`, `/services`, `/tasks`, `/staff`, `/time-attendance`, `/settings`, `/profile`, `/change-password`, `/admin/access-control`, `/manager/access-control`, `/controls`, `/owner`, `/accounting`, `/cash`, `/reconciliation`, `/procurement`, `/recipes`.

## Controls and finance (from the Ecstasy Technologies proposal)

Migrations `20261101`–`20261105` (all included in `yeguaa_full_setup.sql`):

| Area | What it does |
| --- | --- |
| Controls (`/controls`) | Protected audit trail (administrator guest purges also remove linked audit records), approval requests (a different manager must approve), red flags with 20+ detection rules, and alert recipients. |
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

Known gaps: pool tickets/headcount are not built; backups, session lock and failed-login alerts are not built; mobile-money payments taken in the restaurant and pool screens carry no transaction reference unless the cashier records one through `record_payment`.

## Billing and checkout synchronization

Apply `supabase/migrations/20261119_stay_billing_sync.sql` before deploying the updated Billing and Check-out Settlement screens (requires the preceding checkout/security migrations). Each invoice is linked to a saved guest stay, rather than a guest name or a room number alone. Checkout creates or updates that stay's invoice automatically. Billing invoice edits and saved room-service/service charges feed the checkout folio, with source identifiers preventing duplicate charges.

Use **Record payment** in Billing to enter cash, mobile money, card or bank payments, including partial payments. Manager/finance confirmation is required. The same payments reduce the checkout balance, alongside any check-in deposit. Before checkout, invoice receipts are posted as deposits; after checkout, they clear the outstanding receivable. Checkout never posts an earlier invoice receipt a second time. Retry identifiers and room locks protect against duplicate payment requests and competing writes. Invoice status, amount paid and balance are calculated from saved receipts. Settled invoices are read-only; an outstanding balance can still be paid from Billing. Refunds must be recorded through finance, rather than changing an invoice status label.

Both screens refresh on relevant realtime events, local billing changes and window focus. The migration adds missing invoices for historical settlements and links existing invoices only when the guest/stay match is unambiguous. Existing **Paid** legacy invoices are treated as an opening payment credit without creating a second cash receipt or reposting historic payments. Review these credits against the original accounting records. Ambiguous legacy invoices remain unlinked and cannot receive new payments until their stay is reconciled; inspect them with `SELECT id, guest_id, guest_name, check_in_date FROM public.invoices WHERE stay_id IS NULL;`.

Run `npm run test:billing` for PostgreSQL tests of both directions, deposits, partial payments, edits, duplicate retries, same-name guests, historical data and post-checkout receipts. The tests use the existing checkout functions with an isolated ledger fixture that checks balanced postings; they do not touch hosted data.

## Permanent guest deletion

Apply `supabase/migrations/20261118_permanent_guest_deletion.sql` in the hosted Supabase SQL editor before deploying the updated Guests page. The migration creates the purge operation; applying it does not delete any guests.

An active administrator can permanently delete a guest and linked stays, reservations, profiles, notes, invoices, payments, journals, SMS records and audit entries. Matching phone numbers/emails link stays, as on Guest Profiles. Legacy invoices are matched by name, room and check-in date. Unrelated guests and shared configuration are preserved. The confirmation explicitly warns that financial reports change. A missing dependency or constraint failure rolls back the entire operation; the page reports success only after commit. Normal audit and ledger protections are restored before the operation returns. Direct guest-table deletion by staff is revoked.

This erases linked records in the live application database. Supabase backups, exported files, previously delivered emails/SMS and copies cached on other offline devices are outside this operation. No deletion can retract those copies.

Run `npm run test:guest-purge` for the isolated PostgreSQL tests (PGlite, no hosted credentials needed) and `npm run test:server` for client/service regressions. Tests cover administrator checks, rollback on a blocked dependency, complete linked journal removal, trigger restoration and preservation of another guest.

## Department managers and Food & Beverage access

Two roles sit between staff and hotel managers: `fb_manager` (F&B Manager) and `housekeeping_manager`. They are assigned in Access Control (admin only) and are **not** hotel managers (`app_is_manager()` stays false for them).

- New page key `menu` (Menu Management). F&B staff no longer see Menu Management, Bar Inventory, Inventory, Procurement or Recipes by default; the F&B manager does (except Procurement). A saved per-user override always wins over the default.
- Waiters can still take orders and sell stock (`sale` transactions). Stock adjustments, consumption and purchases need the inventory permission.
- Purchase orders, suppliers and supplier invoices stay manager/finance only.
- Enforced in the database by `supabase/migrations/20261125_department_managers.sql` (run it on Supabase) and tested by `supabase/tests/department_managers.test.sql`.

## Bar End of Day and waiter names

- Every bar/restaurant order records the waiter (`server_id`, `server_name`) and its Ghana business date; a waiter cannot record a sale under another person's name. The Orders tab, printed orders and bar receipts show the waiter.
- **Business day = Africa/Accra calendar day.** Each waiter closes only their own sales from the bar's **End of Day** tab (optional cash counted, giving over/short). A closed waiter cannot add sales that day.
- **Midnight is a hard cut.** At 12:00 AM every unclosed waiter is closed automatically (`close_overdue_days()`; scheduled with pg_cron when the extension exists, and also run by the app whenever someone opens the bar, so nothing depends on cron). Orders still open at the cut (not served or not paid) are flagged *carried over* and stay editable; a room charge can still be settled at checkout.
- Closed sales and their items are locked. Only a manager can reopen (`reopen_day`, reason required); a reopened past day stays open until a manager closes it again. Every close/reopen is in `day_close_log`.
- Migration `20261126_end_of_day.sql`; test `supabase/tests/end_of_day.test.sql`. Days before the install date are not swept (`hotel_settings.eod_start`).

## Housekeeping and maintenance sign-off

- **Tasks:** staff mark finished work *Done*, which moves it to **Awaiting Check**. Only the housekeeping manager (or a manager/admin) can set **Completed**, send a task back, or reopen one. The database records who submitted and who approved.
- **Rooms:** housekeepers set a room *Dirty* or *Awaiting Inspection*. *Clean*, *Inspected* and *Out of Service* are the housekeeping manager's. A room awaiting inspection is not ready for check-in.
- **Maintenance tickets:** anyone can open a ticket and mark it *In Progress*; only the housekeeping manager resolves or cancels it. When the last open ticket on a room closes the room returns to Available, *awaiting inspection*.
- The Housekeeping panel shows the manager a daily report (rooms awaiting inspection, tasks awaiting check/completed today, open and resolved tickets).
- Migration `20261127_housekeeping_workflow.sql`; test `supabase/tests/housekeeping_workflow.test.sql`. Supplies requisition for housekeeping comes with the store requisition step.

## Procurement: requisitions, goods received notes and payment checks

- **Store requisition** (Inventory > Requisitions): any staff member asks the Main Store for items for a department location. The department head (F&B manager, housekeeping manager) or a hotel manager approves, and may lower the quantities. A *different* person with Inventory access issues the items, which moves the stock from the Main Store to that location (partial issues are allowed). Nobody approves or issues their own requisition, and status can no longer be edited by hand.
- **Goods received note**: receiving goods now needs the supplier's **waybill or delivery note number**, and records who delivered and the receiver's name. The Procurement > *Goods received* tab prints the numbered GRN with signature lines. GRNs cannot be edited.
- **Checks before payment**: on each supplier invoice finance ticks and numbers the **proforma invoice**, the **tax invoice** and the **waybill**. The Pay button, and the database, refuse payment until all three are checked. A waybill number that differs from the one recorded at goods receipt is flagged.
- Purchase orders keep their two-person approval, except that an **admin may approve an order they created themselves** (migration `20261236_admin_self_approve_orders.sql`, test `admin_self_approve_orders.test.sql`); managers still need someone else. Supplier invoices keep three-way matching against the order and goods received.
- Migration `20261128_procurement_workflow.sql`; test `supabase/tests/procurement_workflow.test.sql`.

## Still to do for Yeguaa

- Replace placeholder logos in `public/` and the hero photos (`public/hero1.jpg`, `public/1.jpg`, `src/assets/hero.jpg` are still Nhyiraba's).
- Set real hotel contact details (address, phone, e-mail, website) in the `HOTEL_CONFIG` blocks of `src/components/Reports.js`, `EnhancedReports*.js`, `BoardLevelReport.js`, and `HOTEL_NAME` / `CHECKOUT_TIME` env vars.
- Offline mode (service worker + local write queue) from the original is **not** ported; `src/offline/*` are no-op stubs so call sites keep working.
- Unit tests for the UI layer were not carried over (server tests were).

## Finance reports and over-and-short

Run `supabase/migrations/20261129_finance_reports.sql` (finance roles only: admin, manager, accountant).

**Accounting → Revenue report** (any day or period, with a printable template):
- net revenue by department, each tax and levy collected separately (payable to the authorities), gross revenue
- receipts by payment method, room nights sold, occupancy, ADR and RevPAR
- prepared, checked and approved signature lines

**Accounting → Over & short** lists every difference in one place, by person:
- cash-up variances (booked to *Cash over and short*, 6090)
- cash declared by waiters at bar End of Day (informational, not booked, so it is never counted twice with the cash-up)
- stock count differences, valued at cost (informational)

Manual journals already go through manager approval (Accounting → Manual journal).

## Kitchen page and End of Day by waiter (bar and kitchen)

Run `supabase/migrations/20261130_kitchen.sql`.

- **Menu Management:** each item has *Served from* Bar or Kitchen. Set your food items to Kitchen (everything is Bar until you do).
- **Kitchen tab** (Bar & Restaurant): kitchen items from every sale appear as tickets with the waiter's name, then move New → Cooking → Ready → Delivered. Kitchen staff (role chef, cook, kitchen, `fb_manager`, managers, or the Kitchen department) cook; the waiter who took the order, or kitchen staff, mark it Delivered. Status can only change from this page. Bar items are served at once and never appear here.
- **End of Day:** each waiter's close now shows Bar and Kitchen sales separately, and how many kitchen items were not yet served. The kitchen can still finish a ticket after the waiter has closed the day; the sale itself stays locked.
- **Kitchen day report** (kitchen managers and finance): per waiter (tickets, items, value, unserved) and per cook (items cooked, average minutes to ready).

## HR and payroll

Run `supabase/migrations/20261201_hr_payroll.sql`. The **HR & Payroll** page (sidebar, Team) is for HR (role `hr` or `hr_manager`, or the HR department), managers and the accountant.

- **HR record (in the staff form):** each staff member's private HR record: Ghana Card number and front/back images, SSNIT and TIN numbers, the emergency contact with their own Ghana Card number and images, basic salary, allowances, bank details. Images are stored in a private bucket that only HR can open. Card numbers must look like `GHA-123456789-0` and cannot be used twice. Salary and allowance changes are logged. Salary, bank account and national ID used to sit on the staff table where every signed-in user could read them; they are moved here and kept off the staff table.
- **Attendance and leave:** clock-ins are stamped by the server (staff cannot back-date or edit them; only HR corrects). A month's attendance shows days present, hours, absences against the roster, paid and unpaid leave and overtime clocked.
- **Payroll** (one run per month): HR prepares it from attendance, adds any overtime hours to pay, bonuses or deductions (each needs a reason), and submits. A *different* manager or accountant approves it, which posts salary cost, PAYE payable, SSNIT payable and net salaries payable to the ledger. Finance then marks it paid (bank, mobile money or cash). Nobody can edit a payroll except through these steps. Payslips print per person.
- **Pay rules:** absent rostered days and unpaid leave are deducted at basic ÷ 26. Overtime is paid at 1.5× hourly only for the hours HR enters. SSNIT is 5.5% employee and 13% employer on basic earned. PAYE uses the monthly bands under **Rates & rules** (managers can change them). Check these figures with GRA and SSNIT before first use; special overtime tax concessions are not applied.

## ADB account (Agricultural Development Bank)

Run `supabase/migrations/20261202_adb_account.sql`. Ledger account 1020 is now **ADB - Agricultural Development Bank**, so every bank receipt, bank-paid supplier invoice or expense and bank-paid salary run already lands in it. **Accounting → ADB account** shows the opening balance, every movement with a running balance, and the closing ledger balance, and flags imported ADB statement lines not yet matched (Reconciliation). **Cash banked / drawn** is recorded by finance with the bank slip or cheque number and approved by a different manager or accountant; approving posts Dr ADB / Cr Cash on hand (or the reverse).

### Lateness and emergency contacts (20261203_payroll_lateness.sql)

Run `supabase/migrations/20261203_payroll_lateness.sql` after the HR migration. On a rostered day, a clock-in later than the shift start plus the grace period (default 15 minutes) counts the whole delay as late minutes, deducted at the hourly rate (basic ÷ pay days ÷ hours per day). HR can waive a line's lateness, or charge it again, with a reason; the payroll shows and prints it. Change the grace period or switch lateness off under HR & Payroll → Rates & rules. The emergency contact moved off the staff table (like salary) into the private HR record; the Staff directory shows a Missing/Complete column, and the HR record is part of each staff member's own Edit form (one form, one Save; this used to be a separate People screen).

## Orders: only your own, or a manager's

Run `supabase/migrations/20261204_own_orders_only.sql`. In the restaurant Orders tab, a staff member can change or delete only an order they took themselves; managers and the F&B manager can change any order. The database enforces it (including the order's items, so an order cannot be emptied line by line), and the buttons are greyed out with the waiter's name. A guest's room-charge order can still be settled at checkout by anyone, and the kitchen page still moves tickets along.

## Room rates and stay types

Run `supabase/migrations/20261205_room_rates_stay_types.sql`. Managers set prices under **Settings → Room rates**: one rate per room type and stay type (tax inclusive). The card starts from today's room prices as the **Overnight** rate.

- **Stay types:** *Overnight* (per night), *Day use* (one flat charge for up to 10 hours) and *Long stay* (cheaper per night, minimum 7 nights). Managers can add types (for example Weekend), set the hours or minimum nights, or hide a type.
- **Booking and check-in** have a Stay type selector; the price shown is the rate card's, and the database stamps the saved price itself, so a screen can no longer send its own price. Staff cannot edit a booking's price afterwards; a rate that is not on the card cannot be booked.
- **Checkout** bills the rate and stay type agreed at booking, not the room's current price, so a later rate change does not reprice a guest already in the house. A day-use guest who stays past the hours, or a long-stay guest who leaves before the minimum nights, is billed at the overnight rate per night.
- Every rate change is logged (old rate, new rate, who, when).

## One Bookings page

Reservations, in-house guests and guest profiles are now tabs of a single **Bookings** page (sidebar, Front Desk), so a front-desk user can take a reservation, check a guest in and look up their history without changing page. Each tab is still controlled by its own page permission (Reservations, Guests); a tab a user cannot open is hidden. The old `/reservations`, `/guests` and `/guest-profiles` links redirect to the matching tab, so bookmarks and notifications keep working. No database change.

## Stock sheet, kitchen alerts, maintenance and the clock-in fix

Run `supabase/migrations/20261206_stock_sheet_kitchen_alerts_clock_in.sql`.

- **Clock-in fix:** a staff member with no staff record used to hit "new row violates row-level security policy for table staff", because the screen tried to insert into the staff table, which only managers may do. The server now creates (or links, by email) the record for the signed-in user, once.
- **End of Day stock sheet** (Restaurant → End of Day): pick a bar or restaurant stock location and a day to see each item's opening stock, received, sold, moved out and remaining, then type the physical count. Variance = counted − remaining; negative is a shortage and is reported to management (red flags). Counts cannot be edited once saved; staff can count today or yesterday, a manager any earlier day. Past days are worked back from today's stock using the recorded sales and transfers. Note: items used through recipes come out of the Main Store, so they appear in the store stock count rather than on a bar's sheet.
- **Kitchen alerts:** when a kitchen item is ordered, every kitchen user (chef, cook, kitchen department, F&B manager) gets a notification, a banner and a chime straight away; more lines on the same order join the same alert. When the kitchen marks a ticket ready, the waiter who took the order is alerted the same way (the F&B team if the order has no waiter). The alerts appear in the notification bell too.
- **Kitchen page** redesigned: live board (updates the moment an order is placed), counters for new / cooking / ready / longest wait, coloured wait timers, the table or room and waiter on each ticket, sound on/off.
- **Menu item cards** (menu management and the bar POS) are now elevated and borderless.
- **Maintenance** is a new tab under Tasks: report a fault against a room (the room goes out of service), see open / in progress / resolved tickets, start work; the housekeeping manager (or a manager) resolves with a note, cancels or reopens.

## Automatic cleaning tasks

Run `supabase/migrations/20261207_auto_cleaning_tasks.sql`. When a guest checks out, the room becomes Dirty and a **Pending cleaning task** ("Clean Room 201 (Executive) - guest checked out") is created under Tasks automatically, and the housekeeping team is notified. The task is High priority and due in an hour if another guest is due in that room today, otherwise Medium and due in three hours. A room never gets two open cleaning tasks. Rooms already dirty when the migration runs get a task too. Staff send the finished task for checking; the housekeeping manager completes it as before.

## End of Day: orders and bar-only stock

Run `supabase/migrations/20261208_end_of_day_orders_bar_stock.sql`.

- **My orders:** End of Day now lists every order the waiter took that day: time, order number, table or room, items, payment method, status and amount. Click an order for its item lines (price, total, served from bar or kitchen, status). Cancelled orders stay listed, struck through. Under **Waiter closes**, managers, the F&B manager and the accountant click **Orders** on any close to see that waiter's orders for that day. A waiter cannot read a colleague's orders.
- **Stock sheet is bar and restaurant only:** only stock locations whose name contains bar, pub, restaurant, kitchen, lounge or grill are offered (e.g. "VIP pub"). The supermarket, housekeeping, pool and main store are excluded, and the database refuses a sheet or count for them. To include another location, add its name to the `restaurant_stock_locations` list in hotel settings (a JSON array of names).

## Deposit / Total / Balance on bookings
The Reservations tab has Deposit, Total and Balance columns, and each reservation under a guest's profile shows the same three figures. Total = agreed room rate × nights (one charge for flat stay types; only the cancellation fee for cancelled reservations). Deposit = what was taken at check-in. Once a stay is checked out, the settled figures are shown. No SQL migration is needed.

## Pre-arrival deposits and live stock on menu cards
Run `supabase/run_in_supabase_20261122_to_20261209.sql` (or just `20261209_reservation_deposits.sql` if the earlier ones are in).
- **Take deposit** (Reservations → row menu) records money received before the guest arrives: amount, method and, for card/mobile money/bank, the payment reference. It is a normal receipt (department Deposit, credited to 2200 guest deposits), so it shows in cash-up. At check-in the advance deposits are attached to the check-in record and the check-out folio deducts them together with any deposit taken at the desk. The Deposit column counts both. Deposits can only be taken before arrival, and for reservations that are not cancelled.
- **Live stock:** bar menu cards show "N left" (amber at 5 or fewer, red "Out of stock" at 0). The number drops as items go into the order and as anyone sells them (realtime on `department_stock`, with a 20 second refresh as fallback). Only items linked to an inventory item show a number.

## Daily sales and stock report
Bar & Restaurant → **Daily Report** (administrators, managers, the F&B manager and the accountant). No SQL migration is needed.
- Pick a business day to see **drinks sold** and **food sold**, each with every item's quantity, unit price and amount, the number of orders and how much is still unpaid (unpaid orders are included in the totals; cancelled orders and lines are left out).
- A line is **food** when its menu item is *Served from* Kitchen, otherwise it counts as a drink, the same split as the Bar and Kitchen columns on End of Day. Items in food categories that are still set to Bar are named in a warning (run `20261232_kitchen_food_stations.sql` or change them in Menu Management).
- Under it, the **stock sheet at the end of the day** for every bar and restaurant stock location (opening, received, sold, moved out, closing, counted, variance) with totals and closing stock at cost. Counts are still entered on the End of Day tab.
- **Print** gives an A4 sheet with signature lines; **Excel** downloads a summary, Drinks, Food and one sheet per stock location.
- Code: `src/components/restaurant/DailySalesReport.jsx`, `src/utils/salesReport.js` (totals, tested by `src/server/__tests__/salesReport.test.js`), `src/utils/salesReportPrint.js`.

## Room report and matching revenue figures
No SQL migration is needed, and the ledger is unchanged.
- **Revenue page:** food and drinks are counted the same way as the Bar & Restaurant Daily Report (by business date, every order that is not cancelled, unpaid included), after discounts. Rooms are counted by the night from the day the guest checks in (`src/utils/roomRevenue.js`), with a **Room report** listing each room, printable.
- **Accounting → Revenue report:** adds the same sales figures and room report above the money-received figures, which still come from the ledger.

## Room revenue by the night

Migration `20261239_nightly_room_revenue.sql`. Each night of a stay is booked as revenue when it starts, paid or not (Dr 1100, Cr 4000 and taxes). Check-out bills calendar nights, clears what the nights booked and posts only the difference. The Daily Report shows owed at start, revenue, money received and owed at end per room, and lists each room night and payment.
