# Yeguaa HMS: product

Written from the code and README on 24th December 2026. Items under "Open questions" are not settled by the code.

## What it is

The management system for Yeguaa International Hotel (Asante Bekwai): front desk, restaurant and bar,
kitchen, pool, housekeeping, maintenance, stores and purchasing, HR and payroll, and accounting, in one
web app that keeps working through Wi-Fi drops and power cuts. Money is in GH₵ and the business day is
the Africa/Accra calendar day.

## Users

| Who | Mainly does |
| --- | --- |
| Front desk | reservations, check-in and check-out, deposits, room charges |
| Waiters and bar staff | take orders, sell, close their own day |
| Kitchen (chef, cook) | work the order board |
| Housekeeping and maintenance, and the housekeeping manager | rooms, tasks and tickets; only the manager signs them off |
| F&B manager | menu, bar stock, recipes |
| HR | staff records, attendance, payroll |
| Accountant | ledger, cash, reconciliation, receivables, taxes |
| Managers and administrators | approvals, controls, reports; administrators manage accounts and page access |
| Owner and directors | owner page and emailed board reports |
| Guests | receive SMS and email; scan a QR code to request pool entry |

## Key flows

1. **Stay:** reservation and deposit, check-in, room charges (restaurant, services), check-out settlement, invoice, balanced ledger entries.
2. **Order:** waiter records a sale, kitchen items appear on the order board (New, Cooking, Ready, Delivered), waiter closes End of Day; unclosed days close at midnight.
3. **Stock and buying:** store requisition with a second person issuing; purchase order with a second approval, goods received note, supplier invoice checks, payment.
4. **Cash control:** blind cash-up, petty cash vouchers, bank and mobile-money reconciliation, over-and-short report.
5. **Housekeeping:** staff mark work done, the manager confirms; rooms awaiting inspection are not ready for check-in.
6. **Oversight:** audit trail, red flags sent daily by SMS or email, owner page, monthly board report.

## Product rules

- Business rules are enforced by the database, not only by hidden buttons.
- Nobody approves their own request.
- Anything taken offline is checked again by the server on upload; refusals are shown to staff to retry or discard.
- Prices include tax (VAT, NHIL, GETFund, Tourism levy).

## Known gaps (from README)

Pool headcount, automated backups, session lock and failed-login alerts are not built. Some hotel
contact details and images still need replacing.

## Open questions

- Is this meant to stay a single-hotel app, or be reused for other hotels?
- Which staff actually use it on shared devices, and which on their own phones?
- Which features are in daily use today and which are built but not yet rolled out?
- Should guests ever have their own login or online booking?
