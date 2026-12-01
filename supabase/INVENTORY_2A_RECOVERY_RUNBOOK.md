# Inventory 2.0 STAGING recovery runbook

> **Status note:** This document contains historical findings. Verify the
> current database state before applying any migration.

Scope: STAGING project `bzejwackkozoqqrxfnrz` only. LIVE project
`fssyblwhkqfarpbjujsb` is strictly excluded.

Do not use `supabase db reset`, `TRUNCATE`, or a production-sized restore as a
first response. Preserve the failed migration output, timestamps, and backup
identifiers.

## Before deployment

1. Confirm the Dashboard project reference is STAGING.
2. Complete `INVENTORY_2A_STAGING_BACKUP.md`.
3. Save the output of both read-only metadata inspections.
4. Record current counts and sums for `products`, `inventory`,
   `stock_movements`, `device_repairs`, and `shift_reports`.
5. Confirm the pending migration objects are absent.
6. Confirm the operator has a tested database connection and the backup is
   readable before applying the migration.

## Migration failure during execution

The migration has an explicit `BEGIN`/`COMMIT`. If an error occurs before
commit, PostgreSQL should abort the transaction and roll back the migration's
DDL and data changes.

1. Stop immediately. Do not rerun the migration blindly.
2. Save the complete SQL Editor error, statement, timestamp, and connection
   identity.
3. In a new read-only SQL Editor query, run:

   ```sql
   SELECT to_regclass('public.inventory_condition_balances');
   SELECT to_regclass('public.inventory_condition_movements');
   SELECT to_regclass('public.inventory_repair_returns');
   SELECT to_regclass('public.inventory_units');
   SELECT to_regclass('public.inventory_installations');
   SELECT to_regclass('public.inventory_issue_destinations');
   ```

4. Rerun the compatibility inspection. Do not drop partially present objects
   until the failure has been diagnosed.
5. If the transaction committed despite the reported client error, treat the
   migration as applied and follow the post-migration failure path.
6. If rollback is confirmed and no objects remain, correct the migration,
   re-review it, and obtain a new explicit approval before retrying.

Do not manually reset `device_repairs_repair_number_seq`. Sequences are
nontransactional and changing one without a controlled reconciliation can
create duplicate or unexpected repair numbers.

## Successful migration, failed application tests

1. Stop application writes to inventory if the failed test indicates a
   correctness or authorization issue. Do not disable RLS.
2. Do not delete the new tables or replay the migration.
3. Capture:
   - failing validation result;
   - object/function definition;
   - affected product, repair, movement, or unit identifiers;
   - before/after counts and balances;
   - current sequence metadata.
4. Run the post-migration validation SQL in read-only mode.
5. If only synthetic test rows exist, remove them through the test transaction
   rollback path. Do not delete real STAGING rows to make a test pass.
6. If a committed synthetic row remains, identify it by its fixed test ID and
   obtain explicit approval before targeted cleanup.
7. If existing data or permissions are affected, restore only the affected
   objects/data from the verified backup under database-owner supervision.
   Prefer a targeted restore into temporary tables followed by reviewed,
   explicit reconciliation over a whole-database restore.
8. Re-run the compatibility and post-validation scripts.
9. Keep the application paused until all FAIL results are resolved and a
   separate approval is given to resume testing.

If only the Dashboard/CSV backup method was used, the CSV files are evidence
and source data for a reviewed targeted SQL correction; they are not an
automatic restore. Compare current rows with the saved CSVs first, then
prepare an explicit, reviewed `INSERT`/`UPDATE` or reconciliation operation.
Do not paste an entire CSV back into a live table without key, foreign-key,
permission, and duplicate checks.

## Restore guidance

The custom dump, when available, is a recovery source, not an instruction to
overwrite STAGING.
Use `pg_restore --list` to inspect its contents first. A full restore can
overwrite unrelated STAGING work and must not be used without a separate
decision. For data recovery, restore selected objects into a temporary schema
or database, compare against the current state, and apply only an approved
targeted correction.

## Abort criteria

Abort deployment or testing if any of the following occurs:

- The project identity is not STAGING.
- The backup cannot be read.
- Existing inventory or movement history changes unexpectedly.
- Legacy RPC behavior changes.
- Shift-report deduction fails.
- Any unauthorized role can mutate inventory.
- RLS or grants are weaker than the approved design.
- A sequence has been reset or manually advanced without an approved plan.
