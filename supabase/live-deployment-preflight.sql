-- Quote Studio LIVE catalog-only preflight.
-- Run only against LIVE after explicit authorization to inspect its catalog.
-- It describes the target immediately before account-approval hardening:
-- missing later-migration objects on an initial baseline run are expected.
-- This file contains no DDL/DML, temporary objects, or account-row queries.
-- It reports evidence; it does not apply or repair migrations.
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;

-- 1. Environment facts. A final account-approval-ready schema has 21 public
-- application tables (profiles plus 20 business tables). The final migration
-- separately requires 27 callable SECURITY DEFINER functions plus is_admin().
SELECT
  current_database() AS database_name,
  current_user AS inspecting_role,
  current_user = 'postgres' AS inspecting_as_postgres,
  current_setting('server_version') AS postgres_version,
  current_setting('server_version_num')::integer >= 170000 AS postgres_17_or_newer,
  pg_catalog.has_database_privilege('postgres', current_database(), 'CREATE')
    AS postgres_has_database_create,
  (
    SELECT count(*)::integer
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = relation.relnamespace
    WHERE namespace.nspname = 'public'
      AND relation.relkind IN ('r', 'p')
  ) AS public_table_count,
  (
    SELECT count(*)::integer
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = relation.relnamespace
    WHERE namespace.nspname = 'public'
      AND relation.relkind IN ('r', 'p')
  ) = 21 AS account_approval_table_count_ok,
  (
    SELECT count(*)::integer
    FROM pg_catalog.pg_proc AS routine
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = routine.pronamespace
    WHERE namespace.nspname = 'public'
      AND routine.prokind IN ('f', 'p')
  ) AS public_function_and_procedure_count,
  (
    SELECT count(*)::integer
    FROM pg_catalog.pg_proc AS routine
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = routine.pronamespace
    WHERE namespace.nspname = 'public'
      AND routine.prokind = 'f'
      AND routine.prosecdef
      AND routine.prorettype <> 'trigger'::regtype
      AND routine.oid <> pg_catalog.to_regprocedure('public.is_admin()')
      AND pg_catalog.has_function_privilege('authenticated', routine.oid, 'EXECUTE')
  ) AS authenticated_secdef_count,
  (
    SELECT count(*)::integer
    FROM pg_catalog.pg_proc AS routine
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = routine.pronamespace
    WHERE namespace.nspname = 'public'
      AND routine.prokind = 'f'
      AND routine.prosecdef
      AND routine.prorettype <> 'trigger'::regtype
      AND routine.oid <> pg_catalog.to_regprocedure('public.is_admin()')
      AND pg_catalog.has_function_privilege('authenticated', routine.oid, 'EXECUTE')
  ) = 27 AS account_approval_function_count_ok,
  pg_catalog.to_regclass('supabase_migrations.schema_migrations') IS NOT NULL
    AS migration_ledger_exists,
  pg_catalog.to_regclass('auth.users') IS NOT NULL AS auth_users_exists,
  pg_catalog.to_regprocedure('auth.uid()') IS NOT NULL AS auth_uid_exists,
  pg_catalog.to_regprocedure('auth.jwt()') IS NOT NULL AS auth_jwt_exists,
  pg_catalog.to_regprocedure('gen_random_uuid()') IS NOT NULL AS gen_random_uuid_exists;

-- 2. Required public relations immediately before account-approval hardening.
WITH expected(table_name) AS (
  VALUES
    ('profiles'),
    ('products'),
    ('customers'),
    ('quote_settings'),
    ('quotes'),
    ('inventory'),
    ('stock_movements'),
    ('quotation_email_log'),
    ('estimate_number_settings'),
    ('projects'),
    ('shift_reports'),
    ('shift_alert_settings'),
    ('shift_alerts'),
    ('shift_alert_reads'),
    ('shift_schedule_settings'),
    ('shift_schedule_time_zone_history'),
    ('shift_schedule_templates'),
    ('shift_schedule_instances'),
    ('employee_shift_default_history'),
    ('shift_assignment_override_history'),
    ('quote_status_history')
)
SELECT
  expected.table_name,
  relation.oid IS NOT NULL AS exists,
  relation.relrowsecurity AS rls_enabled,
  relation.relforcerowsecurity AS force_rls,
  CASE WHEN relation.oid IS NULL THEN 'MISSING'
       WHEN NOT relation.relrowsecurity THEN 'RLS NOT ENABLED'
       ELSE 'present' END AS result
FROM expected
LEFT JOIN pg_catalog.pg_class AS relation
  ON relation.oid = pg_catalog.to_regclass('public.' || expected.table_name)
ORDER BY expected.table_name;

-- 3. Required columns read by the branch migrations and account-approval
-- migration. The reported actual_type is for comparison with the source DDL.
WITH expected(table_name, column_name) AS (
  VALUES
    ('profiles', 'id'), ('profiles', 'full_name'), ('profiles', 'role'), ('profiles', 'created_at'),
    ('products', 'id'), ('products', 'part'), ('products', 'category'), ('products', 'subcategory'),
    ('products', 'description'), ('products', 'supplier'), ('products', 'price'), ('products', 'active'),
    ('products', 'created_at'),
    ('customers', 'id'), ('customers', 'name'), ('customers', 'contact'), ('customers', 'email'),
    ('customers', 'phone'), ('customers', 'address'), ('customers', 'notes'), ('customers', 'created_at'),
    ('quote_settings', 'id'), ('quote_settings', 'markup'), ('quote_settings', 'labor_rate'),
    ('quote_settings', 'tax_rate'), ('quote_settings', 'labor_hours'),
    ('quote_settings', 'validity_days'), ('quote_settings', 'quote_time_zone'),
    ('quotes', 'id'), ('quotes', 'quote_number'), ('quotes', 'customer_id'), ('quotes', 'customer_snapshot'),
    ('quotes', 'items'), ('quotes', 'labor_hours'), ('quotes', 'labor_rate'), ('quotes', 'markup'),
    ('quotes', 'tax_rate'), ('quotes', 'notes'), ('quotes', 'status'), ('quotes', 'created_by'),
    ('quotes', 'created_at'), ('quotes', 'updated_at'), ('quotes', 'project_name'),
    ('quotes', 'root_quote_id'), ('quotes', 'revision_number'), ('quotes', 'source_quote_id'),
    ('quotes', 'original_estimate_date'), ('quotes', 'revision_date'), ('quotes', 'validity_days'),
    ('quotes', 'valid_until'), ('quotes', 'is_current_approved'),
    ('inventory', 'product_id'), ('inventory', 'qty'), ('inventory', 'avg_cost'), ('inventory', 'reorder_level'),
    ('stock_movements', 'id'), ('stock_movements', 'product_id'), ('stock_movements', 'movement_type'),
    ('stock_movements', 'delta'), ('stock_movements', 'qty_after'), ('stock_movements', 'unit_cost'),
    ('stock_movements', 'avg_cost_after'), ('stock_movements', 'reference'), ('stock_movements', 'notes'),
    ('stock_movements', 'actor'), ('stock_movements', 'created_at'), ('stock_movements', 'archived_at'),
    ('stock_movements', 'archived_by'),
    ('quotation_email_log', 'id'), ('quotation_email_log', 'quote_id'), ('quotation_email_log', 'quote_number'),
    ('quotation_email_log', 'customer_email'), ('quotation_email_log', 'sent_by'),
    ('quotation_email_log', 'resend_id'), ('quotation_email_log', 'subject'), ('quotation_email_log', 'detail'),
    ('quotation_email_log', 'delivery_status'), ('quotation_email_log', 'created_at'),
    ('quotation_email_log', 'quote_version_at'),
    ('estimate_number_settings', 'id'), ('estimate_number_settings', 'prefix'),
    ('estimate_number_settings', 'serial_width'), ('estimate_number_settings', 'next_serial'),
    ('projects', 'id'), ('projects', 'name'), ('projects', 'items'), ('projects', 'created_by'),
    ('projects', 'created_at'),
    ('shift_reports', 'id'), ('shift_reports', 'report_date'), ('shift_reports', 'shift_name'),
    ('shift_reports', 'tasks'), ('shift_reports', 'status'), ('shift_reports', 'created_by'),
    ('shift_reports', 'created_at'), ('shift_reports', 'submitted_by'), ('shift_reports', 'submitted_at'),
    ('shift_alert_settings', 'id'), ('shift_alert_settings', 'recipient_roles'),
    ('shift_alert_settings', 'updated_by'), ('shift_alert_settings', 'updated_at'),
    ('shift_alerts', 'id'), ('shift_alerts', 'report_id'), ('shift_alerts', 'task_index'),
    ('shift_alerts', 'recipient_role'), ('shift_alerts', 'task_title'), ('shift_alerts', 'handoff_note'),
    ('shift_alerts', 'created_at'),
    ('shift_alert_reads', 'alert_id'), ('shift_alert_reads', 'user_id'), ('shift_alert_reads', 'read_at'),
    ('shift_schedule_settings', 'id'), ('shift_schedule_settings', 'time_zone'),
    ('shift_schedule_settings', 'updated_by'), ('shift_schedule_settings', 'updated_at'),
    ('shift_schedule_time_zone_history', 'id'), ('shift_schedule_time_zone_history', 'time_zone'),
    ('shift_schedule_time_zone_history', 'effective_from'), ('shift_schedule_time_zone_history', 'changed_by'),
    ('shift_schedule_time_zone_history', 'created_at'),
    ('shift_schedule_templates', 'code'), ('shift_schedule_templates', 'name'),
    ('shift_schedule_templates', 'start_local'), ('shift_schedule_templates', 'end_local'),
    ('shift_schedule_instances', 'id'), ('shift_schedule_instances', 'schedule_kind'),
    ('shift_schedule_instances', 'template_code'), ('shift_schedule_instances', 'local_start_date'),
    ('shift_schedule_instances', 'name'), ('shift_schedule_instances', 'time_zone'),
    ('shift_schedule_instances', 'starts_at'), ('shift_schedule_instances', 'ends_at'),
    ('shift_schedule_instances', 'created_by'), ('shift_schedule_instances', 'created_at'),
    ('employee_shift_default_history', 'id'), ('employee_shift_default_history', 'employee_id'),
    ('employee_shift_default_history', 'template_code'), ('employee_shift_default_history', 'effective_from'),
    ('employee_shift_default_history', 'effective_to'), ('employee_shift_default_history', 'changed_by'),
    ('employee_shift_default_history', 'created_at'),
    ('shift_assignment_override_history', 'id'), ('shift_assignment_override_history', 'shift_instance_id'),
    ('shift_assignment_override_history', 'employee_id'), ('shift_assignment_override_history', 'assigned'),
    ('shift_assignment_override_history', 'effective_at'), ('shift_assignment_override_history', 'changed_by'),
    ('shift_assignment_override_history', 'created_at'),
    ('quote_status_history', 'id'), ('quote_status_history', 'quote_id'),
    ('quote_status_history', 'from_status'), ('quote_status_history', 'to_status'),
    ('quote_status_history', 'changed_by'), ('quote_status_history', 'changed_at'),
    ('quote_status_history', 'note')
)
SELECT
  expected.table_name,
  expected.column_name,
  attribute.attnum IS NOT NULL AS exists,
  CASE WHEN attribute.attnum IS NULL THEN NULL
       ELSE pg_catalog.format_type(attribute.atttypid, attribute.atttypmod) END AS actual_type,
  CASE WHEN relation.oid IS NULL THEN 'TABLE MISSING'
       WHEN attribute.attnum IS NULL THEN 'COLUMN MISSING'
       ELSE 'present; compare type with migration DDL' END AS result
FROM expected
LEFT JOIN pg_catalog.pg_class AS relation
  ON relation.oid = pg_catalog.to_regclass('public.' || expected.table_name)
LEFT JOIN pg_catalog.pg_attribute AS attribute
  ON attribute.attrelid = relation.oid
 AND attribute.attname = expected.column_name
 AND attribute.attnum > 0
 AND NOT attribute.attisdropped
ORDER BY expected.table_name, expected.column_name;

-- 4. Callable SECURITY DEFINER function manifest required by the final
-- account-approval migration. It expects exactly these 28 public signatures:
-- 27 callable functions plus is_admin(). Do not interpret a missing signature
-- as permission to run a prerequisite migration without review.
WITH expected(signature) AS (
  VALUES
    ('public.admin_delete_quote(uuid)'),
    ('public.create_custom_shift(text,timestamp without time zone,timestamp without time zone)'),
    ('public.create_estimate_revision(uuid)'),
    ('public.generate_estimate_number()'),
    ('public.get_estimate_number_settings()'),
    ('public.get_my_shift_alerts()'),
    ('public.get_scheduled_shift_at(timestamp with time zone)'),
    ('public.get_shift_alert_settings()'),
    ('public.get_shift_schedule(date,date,boolean)'),
    ('public.get_shift_schedule_admin_data()'),
    ('public.get_shift_schedule_settings()'),
    ('public.inventory_movement_actor_names()'),
    ('public.is_admin()'),
    ('public.manage_profile(uuid,text,text)'),
    ('public.mark_shift_alert_read(uuid)'),
    ('public.materialize_shift_schedule(date,date)'),
    ('public.quote_studio_business_date()'),
    ('public.record_stock_movement(uuid,text,integer,numeric,text,text)'),
    ('public.save_estimate_number_settings(text,integer)'),
    ('public.save_shift_alert_settings(text[])'),
    ('public.set_employee_default_shift(uuid,text)'),
    ('public.set_estimate_decision(uuid,text)'),
    ('public.set_reorder_level(uuid,integer)'),
    ('public.set_shift_instance_assignment(uuid,uuid,boolean)'),
    ('public.set_shift_schedule_time_zone(text)'),
    ('public.set_stock_movement_archived(uuid,boolean)'),
    ('public.submit_shift_report(uuid)'),
    ('public.sync_estimate_statuses()')
),
resolved AS (
  SELECT expected.signature, pg_catalog.to_regprocedure(expected.signature)::oid AS routine_oid
  FROM expected
)
SELECT
  resolved.signature,
  routine.oid IS NOT NULL AS exists,
  CASE WHEN routine.oid IS NULL THEN NULL ELSE routine.proowner::regrole::text END AS owner,
  routine.prosecdef AS security_definer,
  coalesce(
    EXISTS (
      SELECT 1
      FROM unnest(coalesce(routine.proconfig, ARRAY[]::text[])) AS setting(value)
      WHERE split_part(setting.value, '=', 1) = 'search_path'
        AND btrim(split_part(setting.value, '=', 2), '"') = ''
    ),
    false
  ) AS empty_search_path,
  CASE WHEN routine.oid IS NULL THEN false
       ELSE pg_catalog.has_function_privilege('anon', routine.oid, 'EXECUTE') END AS anon_execute,
  CASE WHEN routine.oid IS NULL THEN false
       ELSE pg_catalog.has_function_privilege('authenticated', routine.oid, 'EXECUTE') END AS authenticated_execute,
  CASE WHEN routine.oid IS NULL THEN false
       ELSE pg_catalog.has_function_privilege('service_role', routine.oid, 'EXECUTE') END AS service_role_execute,
  CASE WHEN routine.oid IS NULL THEN 'MISSING'
       WHEN NOT routine.prosecdef THEN 'NOT SECURITY DEFINER'
       ELSE 'present; review owner, search_path and ACL' END AS result
FROM resolved
LEFT JOIN pg_catalog.pg_proc AS routine ON routine.oid = resolved.routine_oid
ORDER BY resolved.signature;

-- Show unexpected authenticated-callable SECURITY DEFINER functions. The
-- final migration compares this set exactly and aborts on additions/overloads.
WITH expected(signature) AS (
  VALUES
    ('public.admin_delete_quote(uuid)'),
    ('public.create_custom_shift(text,timestamp without time zone,timestamp without time zone)'),
    ('public.create_estimate_revision(uuid)'),
    ('public.generate_estimate_number()'),
    ('public.get_estimate_number_settings()'),
    ('public.get_my_shift_alerts()'),
    ('public.get_scheduled_shift_at(timestamp with time zone)'),
    ('public.get_shift_alert_settings()'),
    ('public.get_shift_schedule(date,date,boolean)'),
    ('public.get_shift_schedule_admin_data()'),
    ('public.get_shift_schedule_settings()'),
    ('public.inventory_movement_actor_names()'),
    ('public.manage_profile(uuid,text,text)'),
    ('public.mark_shift_alert_read(uuid)'),
    ('public.materialize_shift_schedule(date,date)'),
    ('public.quote_studio_business_date()'),
    ('public.record_stock_movement(uuid,text,integer,numeric,text,text)'),
    ('public.save_estimate_number_settings(text,integer)'),
    ('public.save_shift_alert_settings(text[])'),
    ('public.set_employee_default_shift(uuid,text)'),
    ('public.set_estimate_decision(uuid,text)'),
    ('public.set_reorder_level(uuid,integer)'),
    ('public.set_shift_instance_assignment(uuid,uuid,boolean)'),
    ('public.set_shift_schedule_time_zone(text)'),
    ('public.set_stock_movement_archived(uuid,boolean)'),
    ('public.submit_shift_report(uuid)'),
    ('public.sync_estimate_statuses()')
)
SELECT
  routine.oid::regprocedure::text AS unexpected_signature,
  routine.proowner::regrole::text AS owner,
  routine.proconfig AS function_settings
FROM pg_catalog.pg_proc AS routine
JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = routine.pronamespace
WHERE namespace.nspname = 'public'
  AND routine.prokind = 'f'
  AND routine.prosecdef
  AND routine.prorettype <> 'trigger'::regtype
  AND routine.oid <> pg_catalog.to_regprocedure('public.is_admin()')
  AND pg_catalog.has_function_privilege('authenticated', routine.oid, 'EXECUTE')
  AND NOT EXISTS (
    SELECT 1
    FROM expected
    WHERE pg_catalog.to_regprocedure(expected.signature)::oid = routine.oid
  )
ORDER BY unexpected_signature;

-- 5. Required policy names after their prerequisite migrations and before
-- account-approval hardening. Inspect definitions as well as presence.
WITH expected(table_name, policy_name) AS (
  VALUES
    ('profiles', 'profile read own or admin'),
    ('profiles', 'profile update own'),
    ('profiles', 'profile updates restricted to self'),
    ('products', 'products admin delete'),
    ('products', 'products admin insert'),
    ('products', 'products admin update'),
    ('products', 'products read'),
    ('customers', 'customers admin delete'),
    ('customers', 'customers insert'),
    ('customers', 'customers read'),
    ('customers', 'customers update'),
    ('quote_settings', 'Admins insert quotation defaults'),
    ('quote_settings', 'Admins update quotation defaults'),
    ('quote_settings', 'Team members read quotation defaults'),
    ('quotes', 'quotes admin delete'),
    ('quotes', 'quotes insert'),
    ('quotes', 'quotes read'),
    ('quotes', 'quotes update'),
    ('inventory', 'inventory read'),
    ('stock_movements', 'movements read'),
    ('projects', 'Authenticated users can view shared projects'),
    ('projects', 'Authenticated users can create projects'),
    ('projects', 'Project creators and admins can delete projects'),
    ('shift_reports', 'Authenticated users can view shift reports'),
    ('shift_reports', 'Authenticated users can create shift report drafts'),
    ('shift_reports', 'Creators can update their shift report drafts'),
    ('shift_alerts', 'Employees can view handoff alerts for their role'),
    ('quote_status_history', 'quote status history read')
)
SELECT
  expected.table_name,
  expected.policy_name,
  policy.oid IS NOT NULL AS exists,
  policy.polpermissive AS permissive,
  policy.polcmd AS command,
  policy.polroles AS role_oids,
  pg_catalog.pg_get_expr(policy.polqual, policy.polrelid) AS using_expression,
  pg_catalog.pg_get_expr(policy.polwithcheck, policy.polrelid) AS check_expression,
  CASE WHEN relation.oid IS NULL THEN 'TABLE MISSING'
       WHEN policy.oid IS NULL THEN 'POLICY MISSING'
       ELSE 'present; compare expression and role with migration source' END AS result
FROM expected
LEFT JOIN pg_catalog.pg_class AS relation
  ON relation.oid = pg_catalog.to_regclass('public.' || expected.table_name)
LEFT JOIN pg_catalog.pg_policy AS policy
  ON policy.polrelid = relation.oid
 AND policy.polname = expected.policy_name
ORDER BY expected.table_name, expected.policy_name;

-- Account-approval objects and restrictive gates must not already exist before
-- applying that migration; partial prior application requires manual review.
SELECT
  pg_catalog.to_regnamespace('quote_studio_account_private') IS NULL
    AS approval_schema_absent,
  pg_catalog.to_regclass('quote_studio_account_private.account_approvals') IS NULL
    AS approval_registry_absent,
  pg_catalog.to_regclass('quote_studio_account_private.account_approval_audit') IS NULL
    AS approval_audit_absent,
  pg_catalog.to_regprocedure('public.is_account_approved()') IS NULL
    AS approval_rpc_absent,
  pg_catalog.to_regprocedure('public.approve_account_access(uuid,text)') IS NULL
    AS approve_rpc_absent,
  pg_catalog.to_regprocedure('public.revoke_account_access(uuid,text)') IS NULL
    AS revoke_rpc_absent,
  NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_policy
    WHERE polname = 'quote_studio_approved_account_gate'
  ) AS approval_gates_absent;

-- 6. Profile trigger/function prerequisites for the final hardening migration.
SELECT
  routine.oid::regprocedure::text AS function_name,
  routine.proowner::regrole::text AS owner,
  routine.prosecdef AS security_definer,
  routine.proconfig AS function_settings,
  trigger_row.tgname AS trigger_name,
  trigger_row.tgenabled AS trigger_enabled,
  trigger_row.tgtype AS trigger_type,
  CASE WHEN trigger_row.oid IS NULL THEN 'PROFILE GUARD TRIGGER MISSING'
       WHEN trigger_row.tgenabled NOT IN ('O', 'A') THEN 'PROFILE GUARD TRIGGER DISABLED'
       ELSE 'present; verify trigger definition and profile policies' END AS result
FROM pg_catalog.pg_proc AS routine
LEFT JOIN pg_catalog.pg_trigger AS trigger_row
  ON trigger_row.tgfoid = routine.oid
 AND trigger_row.tgrelid = pg_catalog.to_regclass('public.profiles')
 AND NOT trigger_row.tgisinternal
WHERE routine.oid = pg_catalog.to_regprocedure('public.profile_role_write_guard()');

SELECT
  pg_catalog.to_regprocedure('public.profile_role_write_guard()') IS NOT NULL
    AS profile_role_guard_exists,
  pg_catalog.to_regprocedure('public.is_admin()') IS NOT NULL AS is_admin_exists,
  pg_catalog.to_regprocedure('public.save_estimate_number_settings(text,integer)') IS NOT NULL
    AS estimate_settings_rpc_exists,
  pg_catalog.to_regprocedure('public.save_shift_alert_settings(text[])') IS NOT NULL
    AS alert_settings_rpc_exists,
  (
    SELECT count(*)::integer
    FROM pg_catalog.pg_trigger
    WHERE tgrelid = pg_catalog.to_regclass('auth.users')
      AND NOT tgisinternal
  ) AS custom_auth_users_trigger_count;

WITH expected(table_name, trigger_name, expected_type) AS (
  VALUES
    ('profiles', 'profile_role_write_guard', 31),
    ('shift_reports', 'create_shift_alerts_after_report_submission', 17)
)
SELECT
  expected.table_name,
  expected.trigger_name,
  trigger_row.oid IS NOT NULL AS exists,
  trigger_row.tgenabled AS enabled,
  trigger_row.tgtype AS actual_type,
  expected.expected_type,
  trigger_row.oid IS NULL
    OR trigger_row.tgenabled NOT IN ('O', 'A')
    OR trigger_row.tgtype <> expected.expected_type AS mismatch,
  CASE WHEN trigger_row.oid IS NULL THEN 'TRIGGER MISSING'
       ELSE pg_catalog.pg_get_triggerdef(trigger_row.oid) END AS definition
FROM expected
LEFT JOIN pg_catalog.pg_trigger AS trigger_row
  ON trigger_row.tgrelid = pg_catalog.to_regclass('public.' || expected.table_name)
 AND trigger_row.tgname = expected.trigger_name
 AND NOT trigger_row.tgisinternal
ORDER BY expected.table_name, expected.trigger_name;

-- 7. Effective table privileges. This deliberately reports current grants
-- rather than assuming them; RLS policies and ACLs are separate controls.
WITH business_tables(table_name) AS (
  VALUES
    ('products'), ('customers'), ('quote_settings'), ('quotes'), ('inventory'),
    ('stock_movements'), ('quotation_email_log'), ('estimate_number_settings'),
    ('projects'), ('shift_reports'), ('shift_alert_settings'), ('shift_alerts'),
    ('shift_alert_reads'), ('shift_schedule_settings'),
    ('shift_schedule_time_zone_history'), ('shift_schedule_templates'),
    ('shift_schedule_instances'), ('employee_shift_default_history'),
    ('shift_assignment_override_history'), ('quote_status_history')
),
application_roles(role_name) AS (
  VALUES ('anon'), ('authenticated'), ('service_role')
)
SELECT
  business_tables.table_name,
  application_roles.role_name,
  pg_catalog.has_table_privilege(application_roles.role_name, relation.oid, 'SELECT') AS can_select,
  pg_catalog.has_table_privilege(application_roles.role_name, relation.oid, 'INSERT') AS can_insert,
  pg_catalog.has_table_privilege(application_roles.role_name, relation.oid, 'UPDATE') AS can_update,
  pg_catalog.has_table_privilege(application_roles.role_name, relation.oid, 'DELETE') AS can_delete,
  pg_catalog.has_table_privilege(application_roles.role_name, relation.oid, 'TRUNCATE') AS can_truncate,
  pg_catalog.has_table_privilege(application_roles.role_name, relation.oid, 'REFERENCES') AS can_references,
  pg_catalog.has_table_privilege(application_roles.role_name, relation.oid, 'TRIGGER') AS can_trigger,
  pg_catalog.has_table_privilege(application_roles.role_name, relation.oid, 'MAINTAIN') AS can_maintain
FROM business_tables
CROSS JOIN application_roles
LEFT JOIN pg_catalog.pg_class AS relation
  ON relation.oid = pg_catalog.to_regclass('public.' || business_tables.table_name)
ORDER BY business_tables.table_name, application_roles.role_name;

-- The account-approval migration expects service_role to have no profile
-- writes, authenticated full_name-only updates, postgres ownership, and RLS.
SELECT
  pg_catalog.pg_get_userbyid(relation.relowner) AS profiles_owner,
  relation.relrowsecurity AS rls_enabled,
  relation.relforcerowsecurity AS force_rls,
  pg_catalog.has_table_privilege('authenticated', relation.oid, 'SELECT') AS authenticated_select,
  pg_catalog.has_column_privilege('authenticated', relation.oid, 'full_name', 'UPDATE')
    AS authenticated_full_name_update,
  pg_catalog.has_column_privilege('authenticated', relation.oid, 'role', 'UPDATE')
    AS authenticated_role_update,
  pg_catalog.has_table_privilege('service_role', relation.oid, 'INSERT') AS service_role_insert,
  pg_catalog.has_table_privilege('service_role', relation.oid, 'UPDATE') AS service_role_update,
  pg_catalog.has_table_privilege('service_role', relation.oid, 'DELETE') AS service_role_delete,
  pg_catalog.has_table_privilege('service_role', relation.oid, 'TRUNCATE') AS service_role_truncate
FROM pg_catalog.pg_class AS relation
WHERE relation.oid = pg_catalog.to_regclass('public.profiles');

-- Auth/profile linkage required by the profile lifecycle migration.
SELECT EXISTS (
  SELECT 1
  FROM pg_catalog.pg_constraint AS constraint_row
  JOIN pg_catalog.pg_attribute AS profile_id
    ON profile_id.attrelid = constraint_row.conrelid
   AND profile_id.attname = 'id'
   AND profile_id.attnum > 0
   AND NOT profile_id.attisdropped
  JOIN pg_catalog.pg_attribute AS auth_id
    ON auth_id.attrelid = constraint_row.confrelid
   AND auth_id.attname = 'id'
   AND auth_id.attnum > 0
   AND NOT auth_id.attisdropped
  WHERE constraint_row.conrelid = pg_catalog.to_regclass('public.profiles')
    AND constraint_row.confrelid = pg_catalog.to_regclass('auth.users')
    AND constraint_row.contype = 'f'
    AND constraint_row.conkey = ARRAY[profile_id.attnum]::smallint[]
    AND constraint_row.confkey = ARRAY[auth_id.attnum]::smallint[]
    AND constraint_row.confdeltype = 'c'
    AND NOT constraint_row.condeferrable
    AND constraint_row.convalidated
) AS profiles_id_has_validated_auth_users_cascade_fk;

-- The final migration replaces is_admin() and guards all authenticated-callable
-- SECURITY DEFINER functions. Inspect existing policies and definitions before
-- relying on a successful presence check.
SELECT
  policy.schemaname,
  policy.tablename,
  policy.policyname,
  policy.permissive,
  policy.roles,
  policy.cmd,
  policy.qual,
  policy.with_check
FROM pg_catalog.pg_policies AS policy
WHERE policy.schemaname = 'public'
ORDER BY policy.tablename, policy.policyname;

-- 8. Estimate data checks for the LIVE revision backfill. These queries return
-- aggregates only; no quote/customer contents or account identifiers are read.
SELECT
  status,
  count(*)::bigint AS quote_count,
  count(*) FILTER (WHERE created_at IS NULL)::bigint AS missing_created_at,
  count(*) FILTER (WHERE updated_at IS NULL)::bigint AS missing_updated_at
FROM public.quotes
GROUP BY status
ORDER BY status NULLS FIRST;

SELECT
  count(*) FILTER (
    WHERE status IS NULL
       OR status NOT IN ('Draft', 'Ready', 'Sent', 'Approved', 'Rejected', 'Expired')
  )::bigint AS unsupported_status_count,
  count(*) FILTER (
    WHERE quote_number ~ '-R[0-9]+$'
  )::bigint AS reserved_revision_suffix_count,
  count(*)::bigint AS quote_count,
  (
    SELECT count(*)::bigint
    FROM public.quote_settings
  ) AS quote_settings_row_count,
  (
    SELECT count(*)::bigint
    FROM public.quotation_email_log
  ) AS email_log_row_count
FROM public.quotes;

-- Existing Ready rows use created_at as the available legacy issue-date
-- approximation. The LIVE adaptation sets their valid_until to that date + 30;
-- review the count that would already be expired under this rule.
SELECT
  count(*)::bigint AS existing_ready_count,
  count(*) FILTER (
    WHERE (
      (quote.created_at AT TIME ZONE 'America/Los_Angeles')::date + 30
    ) < (
      now() AT TIME ZONE 'America/Los_Angeles'
    )::date
  )::bigint AS ready_quotes_expired_at_migration
FROM public.quotes AS quote
WHERE quote.status = 'Ready';

SELECT
  trigger_row.tgname AS trigger_name,
  trigger_row.tgenabled AS enabled,
  pg_catalog.pg_get_triggerdef(trigger_row.oid) AS trigger_definition
FROM pg_catalog.pg_trigger AS trigger_row
WHERE trigger_row.tgrelid = pg_catalog.to_regclass('public.quotes')
  AND NOT trigger_row.tgisinternal
ORDER BY trigger_row.tgname;

COMMIT;
