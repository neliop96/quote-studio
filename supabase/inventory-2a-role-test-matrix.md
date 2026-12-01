# Inventory 2.0 STAGING role test matrix

> **Status note:** This document contains historical findings. Verify the
> current database state before applying any migration.

Run only after the migration has separate approval and only with synthetic
fixtures. Do not use service-role credentials in the browser.

| Account state | Read approved inventory | Legacy receipt/issue | Condition receipt/issue | Repair receive | Inspection approve | Direct table write |
|---|---:|---:|---:|---:|---:|---:|
| Owner, approved | PASS | PASS | PASS | PASS | PASS | FAIL |
| Admin, approved | PASS | PASS | PASS | PASS | PASS | FAIL |
| Manager, approved | PASS | PASS | PASS | PASS | PASS | FAIL |
| Employee, approved | PASS | FAIL | FAIL | FAIL | FAIL | FAIL |
| Supervisor, approved | PASS | FAIL | FAIL | PASS | FAIL | FAIL |
| Any role, unapproved | FAIL | FAIL | FAIL | FAIL | FAIL | FAIL |
| Any role, revoked/deactivated | FAIL | FAIL | FAIL | FAIL | FAIL | FAIL |

## Test assertions

For each row, record the account identifier without recording credentials or
tokens. A successful authorization test must include both:

1. The expected RPC result or expected `42501` rejection.
2. A read-only balance/ledger check proving no unauthorized mutation occurred.

For approved owner/admin/manager tests, verify:

- New and refurbished receipt requires a verified unit cost.
- Issues cannot make condition quantity negative.
- Condition transfers lock and update both balances.
- Unknown refurbished repair returns remain `avg_cost IS NULL` and
  `cost_status = 'unknown'` or `mixed`.
- Serialized units cannot be issued twice.

For supervisor tests, verify that repair receipt is allowed but condition
stock mutation and inspection approval are rejected.

For all roles, verify direct `INSERT`, `UPDATE`, `DELETE`, and `TRUNCATE` table
operations are rejected or unavailable. Use the approved RPCs instead.

