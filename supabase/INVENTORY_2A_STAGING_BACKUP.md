# Inventory 2.0 STAGING backup procedure

> **Status note:** This document contains historical findings. Verify the
> current database state before applying any migration.

This procedure is for STAGING project `bzejwackkozoqqrxfnrz` only. Do not use
the LIVE project reference `fssyblwhkqfarpbjujsb`.

The Supabase Free plan should not be treated as having PITR available for this
change. Create operator-controlled exports before deployment and retain them
outside the repository. Do not place credentials, access tokens, or dumps in
Git.

## 1. Recommended method: Supabase Dashboard and VS Code

The simplest method for this Windows/VS Code setup is:

1. Supabase Dashboard SQL Editor for read-only queries.
2. Download each result set as CSV.
3. Save the SQL Editor output and catalog definitions as local text files
   outside Git.
4. Use the repository migrations as the authoritative schema/function source.

This method does not require Docker, the Supabase CLI, a third Supabase
project, or a local PostgreSQL installation.

It is a logical pre-deployment backup and evidence package. It is not a
point-in-time snapshot or an automatic one-click restore.

## 2. Confirm the target

Before obtaining a database connection string, verify the Supabase Dashboard
project reference is `bzejwackkozoqqrxfnrz`. Use the STAGING connection string
from the Dashboard's database settings. Never copy a LIVE connection string
into a shell, script, or saved file.

Create a local folder outside the repository, for example:

```text
Quote Studio\staging-backups\2026-11-05-inventory-2a\
```

Do not store credentials, access tokens, or database passwords in this folder.

## 3. Data export in SQL Editor

Open a new query in the STAGING SQL Editor and run the table-export queries
from [inventory-2a-staging-backup-verification.sql](inventory-2a-staging-backup-verification.sql).
The script returns one result set for counts and checks. Save the result as:

```text
00-verification-before.csv
```

Then run each data query below separately and use the SQL Editor's download
result/CSV action:

```sql
SELECT * FROM public.products ORDER BY id;
SELECT * FROM public.inventory ORDER BY product_id;
SELECT * FROM public.stock_movements ORDER BY created_at, id;
SELECT * FROM public.device_repairs ORDER BY created_at, id;
SELECT * FROM public.profiles ORDER BY id;
SELECT * FROM public.customers ORDER BY id;
SELECT * FROM public.projects ORDER BY id;
SELECT * FROM public.shift_reports ORDER BY created_at, id;
```

Save them with these exact names:

```text
products.csv
inventory.csv
stock_movements.csv
device_repairs.csv
profiles.csv
customers.csv
projects.csv
shift_reports.csv
```

Do not run these queries against LIVE.

## 4. Schema, functions, policies, grants, and sequence evidence

Run these read-only scripts in the same STAGING SQL Editor and save the
complete returned output:

- `supabase/inventory-2a-staging-metadata-inspection.sql`
- `supabase/inventory-2a-staging-compatibility-inspection.sql`
- `supabase/inventory-2a-authorization-inspection.sql`
- `supabase/inventory-2a-staging-backup-verification.sql`

Use the SQL Editor's copy/download result feature. Also save the exact
repository migration files in the backup evidence folder:

- `supabase/migrations/20261023155000_original_application_baseline.sql`
- `supabase/migrations/20261025150000_secure_inventory_workflows.sql`
- `supabase/migrations/20261102010000_account_approval_hardening.sql`
- `supabase/migrations/20261104020000_repair_tracking_phase1.sql`
- `supabase/migrations/20261105010000_repair_tracking_product_selection.sql`
- `supabase/migrations/20261105020000_inventory_2_foundation.sql`

The inspection outputs preserve the deployed function definitions, owners,
security mode, search path configuration, RLS policy definitions, effective
grants, table metadata, and sequence metadata.

## 5. Optional stronger backup if `pg_dump` is already installed

This step is optional and does not require Docker, Supabase CLI, or another
Supabase project. Check first:

```powershell
Get-Command pg_dump
Get-Command pg_restore
```

If both commands exist, use the STAGING direct connection string supplied by
the Dashboard:

```powershell
$env:PGPASSWORD = "<STAGING database password>"
pg_dump --dbname="<STAGING connection string>" `
  --format=custom `
  --file="inventory-2a-staging-before.dump" `
  --schema=public `
  --schema=quote_studio_inventory_private `
  --schema=quote_studio_account_private `
  --verbose
Remove-Item Env:PGPASSWORD
```

If successful, save the custom dump outside the repository. A schema-only
dump may also be created:

```powershell
pg_dump --dbname="<STAGING connection string>" `
  --schema-only `
  --schema=public `
  --schema=quote_studio_inventory_private `
  --schema=quote_studio_account_private `
  --file="inventory-2a-staging-schema.sql"
```

Never use an unverified dump to overwrite STAGING.

## 6. Restore expectations and limitations

The Dashboard/CSV method can restore data only through a deliberate, reviewed
SQL import. It is not an atomic restore mechanism. Keep the CSV files for
comparison and recovery, but do not bulk reinsert them automatically.

If migration succeeds but tests fail:

1. Stop testing and preserve the failure output.
2. Run the verification script again and compare counts, sums, and sequence
   metadata with `00-verification-before.csv`.
3. Keep the migration installed while the failure is diagnosed; do not drop
   new objects or reset sequences.
4. Restore only an approved affected row/object using a reviewed SQL change.
5. Prefer a forward fix or targeted reconciliation over whole-database restore.
6. If a full restore is unavoidable and `pg_dump` is available, inspect the
   archive first:

   ```powershell
   pg_restore --list inventory-2a-staging-before.dump
   ```

7. Restore into temporary infrastructure or a temporary schema for comparison
   before considering any targeted STAGING restore.

The proposed backup cannot automatically recover:

- Point-in-time state between exports.
- Database sequences to their exact prior state without a deliberate
  `setval` operation.
- Auth users, passwords, MFA state, or email-confirmation state.
- Storage objects, Edge Function secrets, project settings, or dashboard
  configuration.
- Changes made after the export.
- An atomic whole-project restore using only SQL Editor CSV downloads.

## 7. Backup-readiness checklist

## Confirmed STAGING backup result

The operator has confirmed the following backup artifact:

```text
C:\Users\nelio\Documents\QuoteStudio-Backups\quote-studio-staging-before-inventory-2.dump
```

Confirmed:

- PostgreSQL 17.11 custom-format archive created successfully.
- `pg_dump` exited with code 0.
- `pg_restore --list` can read the archive.
- Archive contains 723 entries.
- Main inventory tables and public RPCs are present.
- Private inventory and account-approval functions are present.
- Public and private table-data entries are present.
- No restore test has been performed.

The archive was created with `--no-owner --no-acl`. It is therefore not a
complete owner/grant backup. Run
[inventory-2a-staging-privilege-export.sql](inventory-2a-staging-privilege-export.sql)
and save its result beside the archive.

The separately required metadata includes:

- Schema owners and schema ACLs.
- Table/view owners and table ACLs.
- Function owners, `SECURITY DEFINER`, configuration, and function ACLs.
- Sequence owners, sequence ACLs, and sequence state.
- RLS enabled/forced flags and policy definitions.
- Default privileges and relevant role memberships, where exposed.

The archive plus the privilege export is the minimum deployment evidence. A
restore rehearsal is an optional improvement when no isolated PostgreSQL target
is available, but recovery remains unverified until one is performed.

Do not approve migration execution until every applicable item is checked:

- [ ] Dashboard project is `bzejwackkozoqqrxfnrz`.
- [ ] LIVE project `fssyblwhkqfarpbjujsb` was not opened or queried.
- [ ] Backup folder is outside Git.
- [ ] Verification CSV is saved.
- [ ] All eight table CSV exports are saved.
- [ ] Metadata, compatibility, authorization, and verification outputs are saved.
- [ ] Repository migration copies are saved with the backup evidence.
- [ ] Repair sequence metadata is saved.
- [ ] The backup timestamp and STAGING project reference are recorded.
- [x] Custom `pg_dump` archive was created and `pg_restore --list` succeeds.
- [ ] Separate owner/grant export is saved.
- [ ] CSV/evidence exports and the archive are stored outside Git.
- [ ] Optional restore rehearsal was completed, or the recovery limitation is
      explicitly accepted.
- [ ] No migration, runtime test, DDL, DML, sequence call, or restore has been
      executed.
