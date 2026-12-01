# Controlled STAGING authorization test procedure

> **Status note:** This document contains historical findings. Verify the
> current database state before applying any migration.

This is a procedure for separate approval. It has not been executed. Do not
run it against LIVE, and do not use service-role credentials as a browser
session.

## Preconditions

1. Confirm STAGING project `bzejwackkozoqqrxfnrz`.
2. Capture the function definitions and grants using
   `inventory-2a-authorization-inspection.sql`.
3. Complete the STAGING backup and record the repair sequence metadata.
4. Create or identify fixed synthetic fixtures in an isolated database. Do not
   create fixtures in STAGING without separate written approval.
5. Prepare one account for each row below, with the account approval state
   verified independently.

## Matrix

| Account | `record_stock_movement` | Condition RPCs | Repair receive | Inspection approval | Shift submit |
|---|---:|---:|---:|---:|---:|
| Approved owner | allow | allow | allow | allow | allow own draft |
| Approved admin | allow | allow | allow | allow | allow own draft |
| Approved manager | allow | allow | allow | allow | allow own draft |
| Approved employee | reject | reject | reject | reject | allow own draft only if existing policy permits |
| Approved supervisor | reject | reject | allow | reject | allow own draft only if existing policy permits |
| Unapproved account | reject | reject | reject | reject | reject |
| Revoked account | reject | reject | reject | reject | reject |

## Execution controls

For each mutation test:

1. Use a fixed synthetic product/customer/project and a unique test reference.
2. Record pre-test inventory, condition balances, movement count, repair-return
   count, and shift-report status.
3. Set only the test session's JWT claims; never alter account approval rows as
   part of the test.
4. Execute one expected-allow or expected-reject call.
5. Check the expected error code and message category.
6. Verify that rejected calls created no movement, balance, destination,
   installation, or repair-return row.
7. Roll back all synthetic data at the end.
8. Recheck the repair sequence metadata; it must not change for this role test.

The direct table-write tests should be privilege probes only. Do not issue
destructive SQL merely to prove a grant is absent.

## Required dedicated cases

- Direct legacy RPC from an unapproved owner-like profile.
- Direct legacy RPC from a revoked account.
- Shift submission by an unapproved employee against their own draft.
- Shift submission against another user's draft.
- Shift submission after the private helper has been replaced.
- Shift deduction preserves `inventory`, `stock_movements`, and
  `legacy_unclassified` quantities.
- Legacy unknown-cost receipt remains rejected without changing quantity or
  valuation.

## Approval evidence

Migration approval requires all expected role outcomes, no unexpected rows,
unchanged sequence metadata, and a successful post-test reconciliation.
