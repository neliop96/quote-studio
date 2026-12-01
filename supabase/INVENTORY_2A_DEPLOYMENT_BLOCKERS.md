# Inventory 2.0 STAGING deployment blockers

> **Status note:** This document contains historical findings. Verify the
> current database state before applying any migration.

## Recommendation

**NO-GO.** Do not apply
`20261105020000_inventory_2_foundation.sql` until the blockers below are
resolved or explicitly accepted by the database/security owner.

No database mutation was performed for this review.

## Evidence from the repository

### Direct inventory callers

The repository search found no browser or Edge Function direct writes to
`public.inventory` or `public.stock_movements`. The application uses:

- [js/inventory.js](../js/inventory.js#L125) for the `record_stock_movement`
  RPC.
- [js/shift-reports.js](../js/shift-reports.js#L291) for the
  `submit_shift_report` RPC.
- [js/core.js](../js/core.js#L121) for read-only inventory and movement
  queries.
- [20261025234000_protect_profile_role_management.sql](migrations/20261025234000_protect_profile_role_management.sql#L283)
  for the admin-only movement archive RPC.

The direct table writes found in the repository are the existing RPC bodies in
[20261025150000_secure_inventory_workflows.sql](migrations/20261025150000_secure_inventory_workflows.sql#L133)
and the new compatibility wrapper in
[20261105020000_inventory_2_foundation.sql](migrations/20261105020000_inventory_2_foundation.sql#L395).

### Migration safety

- The migration uses one transaction:
  [20261105020000_inventory_2_foundation.sql](migrations/20261105020000_inventory_2_foundation.sql#L6)
  and `COMMIT` at line 990.
- New mutation functions use `SECURITY DEFINER`, empty `search_path`, approval
  checks, role checks, and row locks; examples are at lines 482, 579, 695,
  762, 824, and 882.
- Existing balances are copied into `legacy_unclassified` at line 196 without
  changing `inventory` or `stock_movements`.
- Direct writes are revoked at line 207.

### Resolved static finding: legacy RPC approval guard

The deployed definition now explicitly calls
`quote_studio_account_private.require_account_approved()`. It is
`SECURITY DEFINER` with an empty `search_path`, and its effective grant is
limited to the expected application role.

The private inventory helper has no direct authenticated execution grant.
These are static authorization findings only; runtime rejection for
unapproved and revoked accounts still requires controlled role testing.
The revised inspection now marks unexpected `EXECUTE` grants as `FAIL`
instead of silently treating them as `UNKNOWN`.

### Resolved static finding: shift-report helper compatibility

`public.submit_shift_report` is a `SECURITY DEFINER` function that checks
authentication, profile role, report ownership, and report status before
calling the private `record_stock_movement` helper; its body is defined in
[20261023163000_add_shift_reports.sql](migrations/20261023163000_add_shift_reports.sql#L48).

The Inventory 2.0 migration preserves the public function but replaces the
private helper with the compatibility implementation at line 361. The
deployed definition explicitly calls
`quote_studio_account_private.require_account_approved()` and retains the
six-argument private helper call. Static compatibility is PASS.

Runtime shift submission still requires role testing, including own versus
another user's draft and unapproved/revoked accounts. Do not rely on RLS alone
for a `SECURITY DEFINER` function.

### Blocker 3: unknown legacy valuation can stop existing receipts

The migration maps positive legacy stock with `avg_cost <= 0` to
`avg_cost = NULL` and `cost_status = 'unknown'` at lines 196-204. The
compatibility wrapper rejects a new legacy receipt when that balance is
unknown at lines 405-406.

This preserves valuation truth but can interrupt the existing Inventory UI
receipt workflow until an explicit reconciliation process exists. Existing
STAGING has no inventory rows, but this must be assessed against any future
non-empty environment.

### Blocker 4: integration test sequence side effect

The original integration script inserts a `device_repairs` row at line 136.
The repair trigger calls `nextval()` at
[20261104020000_repair_tracking_phase1.sql](migrations/20261104020000_repair_tracking_phase1.sql#L113).
`ROLLBACK` does not undo sequence advancement.

The original script must not be used against STAGING. A safer preparation file
is available at
[inventory-2-foundation.rollback-safe.integration.sql](../tests/inventory-2-foundation.rollback-safe.integration.sql#1).
It never inserts or updates `device_repairs`, and it rolls back all synthetic
fixtures. Repair checks use an existing received, product-linked repair when
one exists and otherwise report a skip.

The rollback-safe script covers legacy receipt/issue, new-condition weighted
average, destination creation, condition transfer, unknown-cost rejection, and
repair return/approval when an eligible repair exists. It does not cover
serialized receipt/duplicate serialized issue, unauthorized role calls, or
shift-report deduction; those require dedicated tests.

### Blocker 5: actual PostgreSQL execution remains unavailable

The repository tests are static/Node tests. The full Node suite currently
passes 131 tests, with 19 skipped and 0 failures. PostgreSQL execution of the
migration and SQL integration tests has not occurred in this environment.

The revised authorization inspection distinguishes static wrapper evidence from
runtime behavior. It reports runtime approval rejection as `UNKNOWN` until
role-based calls are executed in a controlled environment:
[inventory-2a-authorization-inspection.sql](inventory-2a-authorization-inspection.sql#L1).

## Required pre-deployment evidence

1. A verified STAGING custom dump and schema-only dump using
   [INVENTORY_2A_STAGING_BACKUP.md](INVENTORY_2A_STAGING_BACKUP.md).
2. The final function definitions, owners, `SECURITY DEFINER` flags, RLS
   policies, and effective grants from the STAGING SQL Editor.
3. Explicit runtime tests for approved and unapproved legacy RPC calls.
4. Explicit shift-report runtime tests for owner, admin, manager, employee,
   supervisor, unapproved, and revoked accounts.
5. A before/after inventory and movement reconciliation.
6. Successful execution of the rollback-safe integration script in an isolated
   PostgreSQL environment, or a separately approved controlled STAGING test.
7. Review of the post-migration validation SQL:
   [inventory-2a-post-migration-validation.sql](inventory-2a-post-migration-validation.sql#1).

## Manual deployment sequence after blockers are cleared

1. Confirm project reference `bzejwackkozoqqrxfnrz`.
2. Complete and verify the backup procedure.
3. Run the consolidated compatibility inspection.
4. Obtain separate written approval to apply the migration.
5. Apply only `20261105020000_inventory_2_foundation.sql` as the PostgreSQL
   database owner.
6. If it fails, stop and follow
   [INVENTORY_2A_RECOVERY_RUNBOOK.md](INVENTORY_2A_RECOVERY_RUNBOOK.md).
7. Run the post-migration validation SQL.
8. Run the rollback-safe integration checks.
9. Verify legacy receipt/issue and shift-report deductions.
10. Verify role behavior using
    [inventory-2a-role-test-matrix.md](inventory-2a-role-test-matrix.md).
11. Do not proceed to Inventory UI work until all required checks are PASS.
