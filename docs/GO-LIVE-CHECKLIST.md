# Go-live checklist: Vercel and Supabase

Work top to bottom. Tick each box only after you have checked it yourself.
Items marked **(blocker)** must be done before real guests or real money go through the system.

---

## Part 1: Vercel

Project: Yeguaa Hotel Management System, in the Vercel team that hosts the live site (`yeguaainternationalhotel-1301`).

### 1.1 Environment variables (Settings > Environment Variables)

Set each one for **Production**. Use a separate Supabase project for **Preview** (see Part 3).

| Variable | Needed for | Notes |
|---|---|---|
| `NEXT_PUBLIC_SUPABASE_URL` **(blocker)** | whole app | Supabase > Project Settings > API > Project URL |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` **(blocker)** | whole app | The `anon` / publishable key. Safe for browsers. |
| `SUPABASE_SERVICE_KEY` **(blocker)** | creating/deleting staff, password resets, alerts | The `service_role` / secret key. **Server only. Never prefix with `NEXT_PUBLIC_`.** |
| `CRON_SECRET` **(blocker)** | daily red-flag alerts | Any long random string (32+ chars). Vercel Cron sends it automatically. |
| `HOTEL_NAME` | emails, SMS | e.g. Yeguaa International Hotel |
| `CHECKOUT_TIME` | alerts | e.g. 12:00 |
| `FRONTEND_URL` | links in emails | The live site address, with `https://` |
| `EMAIL_SERVICE`, `EMAIL_USER`, `EMAIL_PASSWORD` | approval and booking emails | Use an app password, not the mailbox password. |
| `ARKESEL_API_KEY`, `ARKESEL_SENDER_ID` | SMS | Sender ID must be approved by Arkesel. |
| `BULK_SMS_DAILY_LIMIT` | SMS cost control | Daily cap on bulk SMS. |

Checks:
- [ ] `SUPABASE_SERVICE_KEY` is **not** exposed anywhere in the browser. In the live site, view source and search for it: it must not appear.
- [ ] After adding or changing variables, **redeploy**. Variables only apply to new deployments.
- [ ] Open the live site: no "Setup incomplete" screen.

### 1.2 Deployment settings
- [ ] Settings > Git: Production Branch is `main`.
- [ ] Settings > General: Node.js version is 20.x or newer.
- [ ] Latest production deployment status is **Ready**. Open Build Logs and confirm lint and build both passed.
- [ ] Settings > Cron Jobs: `/api/alerts/dispatch` is listed (daily, 07:00 UTC = 07:00 Ghana time). After the first run, check its log shows 200, not 401.
- [ ] Settings > Deployment Protection: decide who can open Preview deployments (Vercel Authentication recommended). Production stays public.

### 1.3 Verify the security headers
- [ ] Run `curl -sI https://YOUR-SITE/login` and confirm you see `Content-Security-Policy`, `Strict-Transport-Security`, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`.
- [ ] Log in and click through Dashboard, Reservations, Billing, Restaurant, Guests, Settings. Open the browser console (F12) and confirm there are **no red "Content Security Policy" messages**. If one appears, note its address and tell the developer.

### 1.4 Logs and errors
- [ ] Vercel > Logs: search for `[client-error]`. These are browser errors sent by the app. Check this daily in the first two weeks.
- [ ] Turn on email alerts for failed deployments: Settings > Notifications.

### 1.5 Domain (when ready)
- [ ] Add your own domain under Settings > Domains and follow Vercel's DNS instructions.
- [ ] Update `FRONTEND_URL` to the new address and redeploy.
- [ ] Supabase > Authentication > URL Configuration: set **Site URL** and add the new domain to **Redirect URLs** (see 2.2).

---

## Part 2: Supabase

### 2.1 Database migrations **(blocker)**
The code expects every file in `supabase/migrations/` to be applied, in order. The newest one is `20261117_supermarket_and_inventory_requests.sql`.

- [ ] Supabase > Database > Migrations (or SQL editor): compare the applied list with the files in the repo. Apply anything missing, **oldest first**.
- [ ] Pay particular attention to `20261109` to `20261114`. These are the security migrations (staff identity, finance, notifications, stock/pool, checkout, SMS). If they are missing, those protections are not active.
- [ ] Do this on **staging first** if you have one (Part 3).

### 2.2 Authentication (Authentication > Sign In / Providers) **(blocker)**
- [ ] **Disable "Allow new users to sign up".** Staff accounts are created by admins inside the app. If sign-ups are open, anyone on the internet can create a login.
- [ ] Email provider: enabled. Other providers (Google etc.): disabled unless you use them.
- [ ] Minimum password length: 8 or more. Turn on leaked-password protection if your plan offers it.
- [ ] Authentication > URL Configuration: Site URL is the live address; Redirect URLs list only your real domains (no wildcards you do not need).
- [ ] Authentication > Rate Limits: leave the defaults on, or tighten sign-in attempts. This is what protects the login page from password guessing (the app's own rate limits do not cover it).
- [ ] Authentication > Email Templates: wording shows the hotel name.
- [ ] Authentication > Emails > SMTP: the built-in Supabase mailer is heavily limited. Set up your own SMTP so password-reset emails are reliable.

### 2.3 Staff accounts review **(blocker)**
- [ ] Authentication > Users: every account belongs to a real, current employee. Delete or ban anyone who has left.
- [ ] No test or shared accounts (`test@`, `admin@` with a shared password).
- [ ] Only the people who truly need it have the **admin** and **owner** roles. Check the `role` column in the staff table.
- [ ] Every account that still has a default or temporary password has been forced to change it.

### 2.4 Row Level Security
- [ ] Database > Tables: every table in the `public` schema shows RLS **enabled**. Any table with RLS off is readable by anyone holding the public key.
- [ ] Spot-check as a low-role user (e.g. housekeeping): they cannot open Billing, Accounting or staff management, and a direct request for those records is refused.

### 2.5 Run the advisors
- [ ] Project > Advisors > **Security**: open every item. Fix all "ERROR" level items. Note any "WARN" you choose to keep, with a reason.
- [ ] Project > Advisors > **Performance**: add indexes it recommends for tables with many rows (reservations, billing, attendance).

### 2.6 The old Edge function
`supabase/functions/send-approval-email` is the old email path. The app now sends approval emails through its own API route.
- [ ] Edge Functions: if `send-approval-email` is deployed, **delete it**, or confirm it requires a valid logged-in user and cannot be called anonymously. An open email function can be abused to send spam in your name.
- [ ] Remove any secrets that only that function used.

### 2.7 Keys
- [ ] The `service_role` key exists only in Vercel and nowhere else (not in the repo, chat, or screenshots).
- [ ] If the service key has ever been pasted anywhere public, **rotate it** (Project Settings > API) and update Vercel, then redeploy.

---

## Part 3: Backups and a staging copy

### 3.1 Backups **(blocker)**
- [ ] Database > Backups: daily backups are enabled. The free plan does not keep them. If you are on free, upgrade to Pro, or schedule your own export.
- [ ] If you can afford it, enable **Point in Time Recovery** so you can restore to any minute (useful after a staff mistake).
- [ ] **Test a restore once**, into a new project, before you need it. A backup you have never restored is a guess.
- [ ] Write down who can perform a restore and where the steps are.

### 3.2 Staging
- [ ] Create a second Supabase project called `yeguaa-staging`.
- [ ] Apply every migration to it (2.1).
- [ ] In Vercel, set the **Preview** environment variables to the staging project's URL and keys. Use a different `CRON_SECRET`.
- [ ] Never point Preview at the live database.
- [ ] Test every future change on a Preview deployment before merging to `main`.

---

## Part 4: Final acceptance test

Do this on the live site with a manager account, right after the checklist:

- [ ] Sign out and in again. A wrong password is refused.
- [ ] Create a test reservation, check the guest in, add a charge, produce the invoice, check out. Then reverse or remove the test data.
- [ ] Create a staff account as admin. Confirm that person gets a forced password change on first login.
- [ ] Send one SMS and one email to your own number and address.
- [ ] On a real phone: install to home screen, open it, turn on flight mode, and confirm the app still opens and shows saved data with the offline banner. Turn the connection back on and confirm it syncs.
- [ ] Trigger the alert job once (Vercel > Cron Jobs > Run) and confirm recipients get a message.
- [ ] Confirm `[client-error]` lines in Vercel logs are empty or understood.

When every blocker above is ticked, the system is ready to go live.
