# Quote Studio LIVE deployment plan

> **Status note:** This document contains historical findings. Verify the
> current database state before applying any migration. For example, LIVE
> has since been confirmed to already contain `manage_profile()` and
> `profile_role_write_guard()`.

## Status

**Not ready to deploy.** This plan is a dependency and compatibility review only.
No LIVE connection was made and no SQL was executed.

LIVE preflight reports PostgreSQL 17.11, 20 public tables, 24 public functions
(an earlier "25" was a wrong count; the first run of Migration 01 aborted on it
before changing anything), no `supabase_migrations.schema_migrations`, missing `public.quote_status_history`,
and the checked shift-scheduling tables present. Adding `quote_status_history`
would bring the public table count to 21, as the approval migration requires.
The branch scheduling migration defines six scheduling tables; the report says
five were checked, so the adaptation verifies all six and stops if any is absent.
The approval migration also requires exactly 27 authenticated-callable
`SECURITY DEFINER` functions plus `is_admin()`. LIVE lacks `manage_profile(uuid,text,text)`
and `profile_role_write_guard()` (profile-hardening migrations, orders 9-10), which
the approval migration requires; the 24 existing functions are exactly the branch's
pre-estimate functions minus those two. Migration 01 does not need them.
Required quote columns/statuses, function identities, policies, and effective
privileges still need confirmation from the complete preflight output.

Two fail-closed, LIVE-specific adaptations are staged under
[`live-release/`](./live-release/): estimate revisions, then email-version
binding. They are proposals, not approved or executed SQL. They require the
observed 20-table starting inventory and an explicit signature check of the 24
required public functions (no count-only guard; unreviewed extra public functions
also abort; `manage_profile`/`profile_role_write_guard` are tolerated if present) and abort if the schema/data
does not match their assumptions. Confirm with
[`live-deployment-preflight.sql`](./live-deployment-preflight.sql).

The baseline migration explicitly targets an empty STAGING application schema
and must **not** be run on LIVE. Several other files are explicitly staging-only,
local proposals, or review-only. They require separate production approval and
target-specific review before any LIVE change. This branch does not currently
provide an approved, production-ready migration chain.

## Dependency order in the branch

The sequence below is a valid topological order for the complete application
schema described by the branch. It is **not authorization to run these files on
LIVE**. Resolve each file's target/scope warning and compare its preconditions
with LIVE before considering an individually approved production migration.

| Order | Migration | Required dependency / note |
|---|---|---|
| 0 | `20261023155000_original_application_baseline.sql` | Empty application schema, initialized Supabase Auth, roles, and PostgreSQL 17+. **STAGING-only reconstruction; do not apply to existing LIVE.** |
| 1 | `20261023160000_add_project_name_to_quotes.sql` | Baseline `public.quotes`. |
| 2 | `20261023161000_estimate_number_settings.sql` | Baseline `quotes`, `profiles`, `auth.uid()`; initializes settings from existing quote numbers. |
| 3 | `20261023162000_add_shared_projects.sql` | Baseline `profiles`, `auth.uid()`, `gen_random_uuid()`. |
| 4 | `20261023163000_add_shift_reports.sql` | Baseline `profiles`, `products`, `auth.uid()`; creates `shift_reports` and `submit_shift_report()`. |
| 5 | `20261023164000_add_shift_handoff_alerts.sql` | `shift_reports` and `profiles`; adds three alert tables and the report-submission trigger. |
| 6 | `20261025150000_secure_inventory_workflows.sql` | Inventory/products/stock movement tables, `shift_reports`, and the enabled handoff-alert trigger; replaces the stock writer and protects its private helper. **Marked local preparation only.** |
| 7 | `20261025230000_revoke_unsafe_truncate_privileges.sql` | Existing application tables. Revoke only after verifying the target's intended table set and effective ACLs. |
| 8 | `20261025233000_harden_function_execute_privileges.sql` | After order 7; requires its exact 15-function list. **Local proposal only.** Later-created functions still need their own ACL review. |
| 9 | `20261025234000_protect_profile_role_management.sql` | After order 8; requires `profiles`, Auth helpers, and supported existing profile roles. Establishes `is_admin()`, profile guard/trigger, and `manage_profile()`. **Local STAGING proposal.** |
| 10 | `20261026140000_auth_profile_lifecycle.sql` | After order 9; requires the protected profile guard, no pre-existing custom `auth.users` trigger, expected profile FK/columns, and restricted profile ACLs. Adds Auth create/delete triggers. **STAGING-only; separate production approval required.** |
| 11 | `20261027040000_shift_scheduling_phase1.sql` | After order 9 (`is_admin()` and profiles); creates six schedule tables/private schema and scheduling RPCs. |
| 12 | `20261028010000_fix_overnight_shift_detection.sql` | Replaces `get_shift_schedule(date,date,boolean)` from order 11. |
| 13 | `live-release/01_estimate_drafts_revisions.sql` | Adaptation of 20261029010000; requires the observed 20-table state, the 24 explicitly named functions, all base quote columns, allowed statuses, and no existing revision objects. Adds missing history/revision schema. Do not substitute the STAGING source file. |
| 14 | `live-release/02_estimate_email_version_binding.sql` | Adaptation of 20261029020000; requires step 13 complete, 21 tables, the expected status-sync function, and no existing `quote_version_at` or account-approval schema. |
| 15 | `20261102010000_account_approval_hardening.sql` | Final integration gate: PostgreSQL 17+, protected profile role guard, owner-aware settings RPCs, all 20 listed business tables plus `profiles` (21 public tables total), and exactly the reviewed callable-function manifest. Estimate/scheduling migrations must supply that manifest. Bootstrap a verified existing LIVE owner separately before enabling application access. **Approval plan is STAGING-only; not LIVE-approved.** |

`20261026121000_provision_auth_user_profiles.sql` is **not in this order**:
it is an incompatible, unexecuted proposal explicitly superseded by
`20261026140000_auth_profile_lifecycle.sql`. Never apply both.

The final account-approval migration requires every callable function from the
estimate and scheduling migrations; therefore those feature migrations must be
completed before it. The email version-binding migration is not a direct
account-approval prerequisite, but if selected it must follow estimate revisions.
The inventory hardening migration follows shift reports and handoff alerts
because its prerequisite checks require their schema and trigger.

### Estimate migration effects and deployment sequence

1. Apply `live-release/01_estimate_drafts_revisions.sql` only after a complete
   LIVE catalog/data review and explicit production approval. It adds settings
   and quote columns/constraints/indexes, three quote triggers, estimate
   functions, and `quote_status_history`; it backfills `root_quote_id`,
   `original_estimate_date`, `is_current_approved`, and one history row per
   existing quote. It does not change existing quote contents, numbers, or
   statuses. Legacy Draft rows retain a null issue date. Legacy non-Draft dates
   use `created_at` in the quote time zone. Legacy Sent/Approved/Rejected/
   Expired rows keep `valid_until` null. Existing Ready rows receive
   `created_at`-based `valid_until` at 30 days; this is an explicit adaptation
   so Ready quotes sent after migration have a validity date. The script aborts
   if any Ready row would already be expired under that rule; review and resolve
   those rows before retrying. It also aborts on pre-existing `-R<number>`
   quote numbers, null timestamps, unsupported statuses, or existing quote
   triggers. The new status-history table gets one snapshot row for every quote.
   The identity sequence is explicitly revoked from application roles.
2. Then apply `live-release/02_estimate_email_version_binding.sql`. It adds a
   nullable `quotation_email_log.quote_version_at` without backfilling historic
   email rows and replaces `sync_estimate_statuses()`. New email rows bind
   status changes to exact quote versions; old null-version rows retain the
   prior timestamp rule. This is optional for the approval migration's
   signature manifest but should precede it if selected.
3. Rerun the catalog preflight and reconcile all function signatures, policy
   definitions, triggers, and ACLs. Only then can the account-approval
   migration be separately evaluated. Its existing file and plan are
   STAGING-scoped; no LIVE bootstrap/execution path is approved here.

Do not open LIVE traffic between these schema changes. The first migration's
status-history table and RPCs are not yet behind the account-approval gate until
that separate, approved hardening step is completed.

## LIVE-specific gates before any approved release

1. Run the preflight SQL in a read-only LIVE session before changes to record
   the starting catalog, then rerun after approved prerequisite migrations and
   before account-approval hardening. Missing later-migration objects on the
   first run are expected. Preserve both outputs; the script does not identify
   a migration version from filenames.
2. No migration ledger exists. Do not run `supabase db push`, insert guessed
   history rows, or replay the branch from its baseline. Reconcile each
   migration's effects against the actual LIVE catalog and retain an externally
   reviewed execution record. Non-idempotent files must never be replayed just
   because their version is absent from a ledger.
3. Treat missing prerequisite objects or any policy/ACL/function mismatch as a
   stop condition. Resolve differences with a LIVE-specific migration and
   review; do not hand-edit SQL during execution or bypass migration guards.
4. Approve production scope separately for the files marked staging-only,
   local proposal, STAGING-first, or review-only. The current branch's documents
   explicitly do not authorize their LIVE application.
5. Before account approval is enabled, independently identify and verify the
   existing LIVE owner Auth user and ensure an owner profile exists. The
   migration does not infer approval from `profiles.role`; no owner bootstrap
   means no approved account can access business data.
6. After separately approved changes, rerun catalog checks, verify the owner
   bootstrap and account-access policies, then perform application compatibility
   and operational validation before opening LIVE traffic.

This plan does not cover executing migrations, changing frontend configuration,
or deploying application/Edge Function code.

## LIVE security release (after estimate migrations 01 and 02)

Owner UUID (LIVE only): d2ae9c42-23bf-4e53-a9dd-343088c5afa3. Never use the STAGING UUID or the STAGING preflight/post-check scripts.
Untested SQL: no database was available to execute the new files.

Order (maintenance window, fresh backup first, traffic closed):
1. `live-release/03_security_preflight.sql` (read-only). Require OVERALL PASS; record the profiles fingerprint.
2. `migrations/20261025230000_revoke_unsafe_truncate_privileges.sql` (SHA-256 0FD82A97B0A568272B30033A96DDC60DA1235DE740EADBF5F1A91EA38F4B843D)
3. `migrations/20261025233000_harden_function_execute_privileges.sql` (696CA90461BC7E680BE9647BA9065B91556A91A429C3EE33A6656D87AEAC3EEC)
4. `migrations/20261025234000_protect_profile_role_management.sql` (8E611D0218D45B0FA0ED01386C77DAA9D34C444C8D107F71F9AC309B8DE6D064)
5. `migrations/20261102010000_account_approval_hardening.sql` (8B563DFE048C7E4151DB562DCB2FFE1C5AD413A0BA7A9DFDF09AD3F949714FAD); its own preflight must pass.
6. `live-release/04_owner_bootstrap.sql` immediately after step 5 (set the real change ticket reference first).
7. `live-release/05_security_post_deploy_check.sql`; require OVERALL PASS.
8. Deploy the approval-aware frontend and `send-quotation` Edge Function, then owner approves users one at a time, then reopen traffic.

Not applied: `20261026140000_auth_profile_lifecycle.sql` (STAGING-only) and `20261026121000` (superseded).

Impact and open items:
- Non-owner users keep rows, UUIDs and roles but are denied until approved.
- Everyone is locked out between step 5 and step 6; run them back to back.
- Without the lifecycle migration, new profiles and Auth-user deletion need postgres or `manage_profile`.
- `quote_studio_inventory_private` state on LIVE is unverified (see 03 INFO row).

## LIVE Repair Tracking prerequisites — prepared, not runtime-validated

The LIVE-specific artifacts are
[`live-release/08_repair_tracking_phase1.sql`](./live-release/08_repair_tracking_phase1.sql)
and
[`live-release/09_repair_tracking_product_selection.sql`](./live-release/09_repair_tracking_product_selection.sql).
They are forward-only adaptations of the two STAGING migrations; the original
STAGING files remain unchanged. They are separate transactions and are not
included in the Inventory 2.0 atomic package.

Apply order for a future, explicitly approved deployment:

1. Verify the LIVE project independently, obtain a fresh backup, and confirm
   the expected profile/account-approval routines, grants, profile-role trigger,
   and absence of repair conflicts. Phase 1 fails closed on any mismatch.
2. Apply `08_repair_tracking_phase1.sql` as `postgres`. It creates the repair
   table, sequence, role-based policies, and restrictive account-approval
   policy. The SECURITY DEFINER row trigger also calls
   `require_account_approved()` explicitly before processing the row, so its
   privileged context cannot rely on RLS as the only approval check.
3. After Phase 1 commits, apply `09_repair_tracking_product_selection.sql`.
   It locks products and repairs, checks the exact Phase 1 guard fingerprint
   (`274c9bbd895670b10493e6b99a1278bd75492c8022450af3c2ad5b382b8812f6`),
   enabled trigger and restrictive approval policy, then extends the guard
   while retaining the explicit approval call. Its product-creation
   SECURITY DEFINER RPC checks approval and operational role in its body and
   creates no inventory or movement rows. It fails closed if any enabled
   product trigger could add unreviewed SECURITY DEFINER side effects; inspect
   and explicitly review such a trigger before preparing any adjustment.
4. Verify Phase 2’s guard fingerprint and function grants/policies, then run
   the read-only compatibility preflight and inventory checks. Apply
   `live-release/07_inventory_2_atomic_deploy.sql` only later, as its own
   reviewed single transaction. It expects repair prerequisites to exist and
   fail-closes if their schemas or definitions differ.

Each repair artifact has exactly one `BEGIN`/`COMMIT`. Stop immediately on any
error and issue `ROLLBACK` before retrying; no statements after a failure may
be continued in the same transaction. Before `COMMIT`, PostgreSQL rolls back
the phase’s DDL and data effects. After a phase commits, do not drop its tables,
columns, policies, or sequence as a rollback: repairs/product metadata may
already exist. Recovery then requires a separately reviewed forward corrective
migration and backup-based recovery only under an approved incident plan.
Phase 1 and Phase 2 are independent, forward-only transactions; an interruption
between them leaves Phase 1 installed and Phase 2 safely pending. Do not apply
the Inventory package until both are validated. Keep repair UI/API writes
quiesced and do not deploy frontend code between the two commits; Phase 1
objects become directly available to authenticated roles once its transaction
commits.

### PostgreSQL 17/Supabase-compatible isolated test gate

Before LIVE approval, apply both artifacts in order to a disposable PostgreSQL
17 Supabase-compatible database using sanitized schema and test users. Verify:

- clean application and transaction rollback for deliberate preflight,
  statement, and postcondition failures; Phase 2 must reject a modified Phase 1
  guard fingerprint or missing/changed restrictive approval policy;
- approved/unapproved users across owner, admin, manager, supervisor, user,
  employee, viewer, anon, service-role, and unauthenticated contexts;
- unauthenticated and unapproved repair inserts/updates are rejected by both
  the explicit SECURITY DEFINER trigger guard and table RLS; approved role
  access follows the policies and column grants, and viewer/anon/service role
  writes remain denied;
- `manage_profile`/profile trigger controls prevent self-role changes and
  non-owner assignment of privileged roles; exercise the actual Supabase RPC
  identity so `session_user` behavior is observed rather than assumed;
- repair number generation, immutable audit fields, status transitions,
  sequence permissions, product link/snapshot immutability, inactive-product
  rejection, and case-insensitive trimmed part uniqueness;
- product RPC rejects unapproved accounts and disallowed roles, grants only
  authenticated execution, and creates no stock, inventory, or condition
  movement rows.

Offline static tests do not satisfy this gate. No SQL has been run against LIVE
or STAGING, no runtime authorization behavior is certified here, and deployment
remains **NO-GO** pending isolated runtime testing and target-specific approval.

## Inventory 2.0 LIVE compatibility release — NO-GO pending target verification

The proposed Inventory 2.0 changes are packaged in
[`live-release/07_inventory_2_atomic_deploy.sql`](./live-release/07_inventory_2_atomic_deploy.sql).
That generated file is the only proposed execution artifact. Its internal
sequence is:

1. `live-release/06_inventory_2_function_compatibility.sql` — require the exact
   inspected LIVE caller and account-approval fingerprints, then install
   canonical callers that retain account approval, role checks and report
   ownership checks.
2. `20261105020000_inventory_2_foundation.sql` — add the condition inventory
   model and private helper implementation without changing legacy quantities
   or movement history.
3. `20261105021000_fix_inventory_private_helper_overload.sql` — explicitly
   pass `NULL::uuid` from both known six-argument callers so they resolve to
   the seven-argument helper without changing either private overload.
4. `20261116060000_inventory_2_bulk_safety.sql` — restrict legacy and shift
   bulk writes to classified bulk products, preserve classification and
   reconciliation safeguards, and rename the six-argument helper to its
   compatibility name.

Do not run the bridge or any component migration separately. The package
removes each component's transaction envelope and retains one outer
`BEGIN`/`COMMIT`; its assertions run before that sole `COMMIT`. Any error must
stop the SQL client and leave the transaction uncommitted; explicitly issue
`ROLLBACK` before retrying. After the `COMMIT`, recovery is not a transaction
rollback: use the verified backup or a separately reviewed forward corrective
migration.

Before granting production approval, require all of the following:

- Confirm the SQL Editor is connected to LIVE project `fssyblwhkqfarpbjujsb`
  and PostgreSQL 17+, and preserve a fresh verified backup.
- Quiesce inventory receiving/issuing and shift-report submissions for the
  entire package run. The bridge takes write-conflicting locks on products,
  inventory, movements, and shift reports.
- Run the repository-only package and offline tests, then run a separately
  reviewed read-only compatibility preflight against LIVE. The actual source
  function and account-approval hashes, owners, security properties, defaults,
  search paths, ACLs, schema state, and dependencies must match the pinned
  preconditions. Any mismatch is a stop; do not add a new accepted hash or
  bypass an assertion.
- Independently verify that the LIVE repair-tracking prerequisites required
  by Foundation already exist and match its preflight. Apply the LIVE-specific
  repair prerequisites in `live-release/08_repair_tracking_phase1.sql` then
  `live-release/09_repair_tracking_product_selection.sql` in their own
  approved transactions before the atomic package. Do not apply their
  STAGING-scoped source migrations to LIVE. Bulk safety also stops if repair
  returns have pending inspections.
- Review the classification rollout before reopening writes. Existing
  products remain unclassified, not Bulk; only explicitly classified Bulk
  products can use legacy bulk stock operations. Reconcile legacy balances
  and cost status without merging legacy quantities or valuations into
  condition balances by assumption.

After an approved run, require successful in-transaction assertions and
`COMMIT`, then perform a read-only catalog/data postflight before reopening
traffic. Verify both public callers' exact fingerprints, security/owner/search
path/grants and explicit seventh `NULL::uuid`; exactly one seven-argument
private helper with four defaults; the renamed six-argument compatibility
helper; the bulk helper fingerprint; serialized-product blocking; legacy
balance reconciliation; and unchanged pre-deployment inventory quantities,
costs, movement history, quotations, shift reports, and repairs. Do not treat
the package as applied if the client reports any SQL error.

Deploy the frontend separately only after database postflight. Verify the
production build's Supabase URL/project reference and public key against LIVE
without exposing service credentials; do not reuse STAGING configuration.
Exercise receiving, issuing, balances, costs, and movement history with
approved roles before reopening normal traffic. The current repository review
does not verify a LIVE frontend build/configuration or actual database
prerequisites, so the release remains **NO-GO** until those checks and an
isolated PostgreSQL 17 execution of the complete package succeed.
