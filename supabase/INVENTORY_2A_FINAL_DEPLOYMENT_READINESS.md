# Inventory 2.0 final STAGING deployment readiness

> **Status note:** This document contains historical findings. Verify the
> current database state before applying any migration.

Target: STAGING project `bzejwackkozoqqrxfnrz`.

LIVE project `fssyblwhkqfarpbjujsb` is strictly excluded.

## Recommendation: NO-GO

The backup requirement is substantially satisfied, but the migration is not
ready for execution because runtime PostgreSQL and role tests have not been
completed. No migration or database mutation has been performed.

## Verified backup evidence

The custom-format archive is:

```text
C:\Users\nelio\Documents\QuoteStudio-Backups\quote-studio-staging-before-inventory-2.dump
```

Confirmed by the operator:

- PostgreSQL 17.11 archive.
- `pg_dump` exit code 0.
- `pg_restore --list` succeeds.
- 723 archive entries.
- Inventory tables and public RPCs included.
- Private inventory and account-approval functions included.
- Public/private table-data entries included.
- Archive uses `--no-owner --no-acl`.
- No restore rehearsal has been performed.

Because owner and ACL metadata was excluded, the separate
[inventory-2a-staging-privilege-export.sql](inventory-2a-staging-privilege-export.sql)
must still be run and saved.

## Migration compatibility review

The pending migration is additive and uses a single transaction:
[20261105020000_inventory_2_foundation.sql](migrations/20261105020000_inventory_2_foundation.sql#L6).

Compatibility positives:

- Existing `inventory` and `stock_movements` rows are not deleted or rewritten.
- Existing balances are represented as `legacy_unclassified`.
- The six-argument private movement helper remains available for shift reports.
- New mutation functions use approval checks, role checks, row locks, empty
  `search_path`, and restricted grants.
- Direct table writes are revoked from application roles and `service_role`.

Required runtime confirmation:

- Legacy receipt and issue still update the compatibility projection.
- Shift-report deduction still writes the expected legacy movement.
- No negative condition balance is possible.
- Duplicate repair returns and serialized issues are rejected/idempotent.
- Unknown valuation remains explicit.
- Owner/admin/manager/employee/supervisor/unapproved/revoked behavior matches
  the approved matrix.

## Integration-test review

The original integration script is not safe for STAGING because it inserts a
repair row and advances the nontransactional repair sequence:
[inventory-2-foundation.integration.sql](../tests/inventory-2-foundation.integration.sql#L136).

Use the rollback-safe preparation instead:
[inventory-2-foundation.rollback-safe.integration.sql](../tests/inventory-2-foundation.rollback-safe.integration.sql#L1).

It does not insert or update `device_repairs` and does not call `nextval`,
`currval`, or `setval`. It covers legacy movement, new stock, weighted average,
destinations, transfers, unknown-cost rejection, and conditional repair
return/approval.

It does not cover serialized flows, role rejection, or shift-report deduction.
Those remain mandatory dedicated tests.

## Mandatory blockers

- [ ] Privilege export saved and reviewed.
- [ ] Runtime authorization tests completed for all required roles.
- [ ] Legacy RPC approval behavior verified with approved, unapproved, and
      revoked accounts.
- [ ] Shift-report ownership, approval, role, and deduction tests completed.
- [ ] Rollback-safe PostgreSQL integration test executed in an approved
      isolated or controlled environment.
- [ ] Before/after inventory and movement reconciliation completed.
- [ ] Unknown legacy-cost handling explicitly accepted or reconciliation support
      approved.
- [ ] Separate written approval to apply the migration obtained.

## Optional improvements

- Restore rehearsal using a disposable local PostgreSQL target.
- Add the valuation-only legacy reconciliation table/RPC before environments
  contain unknown-cost legacy stock.
- Add dedicated serialized, role, and shift-report SQL integration fixtures.
- Generate an archive with owner/ACL metadata if the connection policy allows
  it; otherwise retain the separate privilege export.

## Ordered deployment checklist after approval

1. Confirm the Dashboard project is STAGING `bzejwackkozoqqrxfnrz`.
2. Confirm LIVE was not opened or queried.
3. Save the custom archive, CSV exports, metadata inspections, and privilege
   export outside Git.
4. Verify the archive with `pg_restore --list`.
5. Confirm all mandatory blockers above are checked.
6. Obtain explicit written migration approval.
7. Apply only `20261105020000_inventory_2_foundation.sql` as the database owner.
8. If execution fails, stop and follow
   [INVENTORY_2A_RECOVERY_RUNBOOK.md](INVENTORY_2A_RECOVERY_RUNBOOK.md).
9. Run post-migration object, permission, RLS, and reconciliation checks.
10. Run the approved rollback-safe and dedicated runtime tests.
11. Stop immediately on any unexpected count, quantity, grant, sequence, or
    authorization result.
12. Proceed to Inventory UI work only after all mandatory checks pass.
