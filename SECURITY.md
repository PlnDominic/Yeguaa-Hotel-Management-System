# Yeguaa HMS: security

Written from the code and migrations on 24th December 2026. This repository is public: **do not record
unfixed vulnerabilities, live addresses, account names or secret values here.** Report them privately to
the maintainer.

## What we protect

Guest personal data and stay history; payments, cash and the ledger; staff HR records, including Ghana
Card images, salaries and bank details; staff accounts; SMS credit and the hotel's email account.

## Threat model

| Who | What they might try |
| --- | --- |
| Anyone on the internet | use the public Supabase URL and anon key directly, guess passwords, spam the public forms |
| Signed-in staff | read or change what their role should not, approve their own request, hide cash or stock shortages |
| Someone holding a staff phone or front-desk PC | read cached guest data, reuse a live session |
| A leaked server secret | full database access (service key), sending SMS or email as the hotel |

Out of scope: a compromise of Supabase, Vercel, or the SMS and email providers themselves.

## Controls in the code

- **Auth:** Supabase Auth. Staff accounts are created on the server by managers or administrators; new accounts must change the temporary password. Password rules in `src/server/passwordRules.js`. Login goes through `/api/auth/login`, which rate limits and locks after repeated failures.
- **Sessions:** database checks require a live staff session, so a revoked account loses access.
- **RLS:** all tables created by the migrations have row level security. Privileged writes have extra restrictive policies; staff cannot change their own role or department.
- **Separation of duties:** approvals, cash, procurement and requisitions require a second person.
- **Audit:** money, stock, price and access changes are logged in a protected audit trail (administrator guest purges also remove linked records).
- **API routes:** read the role from the database for the bearer token, never from the request body. Cron routes require `CRON_SECRET`.
- **Headers:** CSP, HSTS, frame denial and related headers in `next.config.mjs`.
- **Claude Code:** `.claude/settings.json` blocks reading `.env` files and keys, force pushes and production changes.

## Secrets

- Live only in Vercel environment variables and local `.env.local` (ignored by git). `.env.example` holds names and placeholders only.
- `SUPABASE_SERVICE_KEY` is server only and never `NEXT_PUBLIC_`. The anon key is public by design: RLS is the protection.
- If a secret is exposed: rotate it at the provider, update Vercel, redeploy.

## Rules for changes

- A new table enables RLS and gets policies in the same migration.
- A new `SECURITY DEFINER` function sets `search_path`, checks the caller's role, and revokes `EXECUTE` from `PUBLIC` and `anon` unless it is meant to be public.
- A new API route authenticates first, validates input and is rate limited.
- Anything public (no sign-in) may only insert, never read.

## Known limits

- API rate limits are held in each server instance's memory, so they are not a hard global cap.
- The content security policy still allows inline scripts, which Next.js needs as currently configured.
- Offline mode keeps hotel data on the device for up to 14 days until sign-out; shared devices need a screen lock and sign-out.
- Failed-login alerts, session lock and automated backups are not built.
- The repository cannot show the live project's settings (sign-up, rate limits, applied migrations, extra objects).

## Open questions

- Are all migrations applied to the live project, and does it hold anything that is not in them?
- Is public sign-up turned off in Supabase Auth (`docs/GO-LIVE-CHECKLIST.md`, 2.2)?
- Are backups on and has a restore been tested?
- Should this repository be private?
