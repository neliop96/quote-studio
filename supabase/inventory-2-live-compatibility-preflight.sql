-- Quote Studio Inventory 2.0 LIVE compatibility preflight.
-- Intended target: LIVE fssyblwhkqfarpbjujsb. Confirm the project in the
-- Supabase dashboard independently; SQL catalog data cannot prove project ref.
-- Run only after authorization, in the SQL Editor as a privileged reader.
-- Before running ANY statement, independently verify that the session's
-- effective search_path resolves pg_catalog before every other schema.
-- An untrusted search_path can cause even a SELECT to invoke attacker-defined
-- operators or functions. This script does not change the session setting.
-- This also assumes trusted database extensions, table access methods,
-- indexes and collations; SELECT can invoke code supplied by such objects.
-- This file is SELECT-only. query_to_xml executes only the fixed SELECT
-- statements below; no application RPC, sequence, temporary object or write is
-- used. Counts scan tables and can be costly; allow for statement timeouts.
-- Dynamic scans also require EXECUTE on pg_catalog.query_to_xml and a server
-- built with XML support; failures and timeouts must not be read as zero.
--
-- Results from the SQL Editor may be shown one result set at a time: run each
-- SELECT separately if necessary and retain every result. Queries use separate
-- snapshots; repeat after pausing writes before making deployment decisions.
-- RLS or insufficient privileges can hide rows. postgres/bypass-RLS is
-- required for reliable counts; review the reported role and table privileges.
-- Missing tables, missing columns, or lack of SELECT yield UNKNOWN, not zero.
-- A zero count is meaningful only with status OBSERVED.
-- For safety, data scans refuse partitioned tables and tables with children;
-- review these cases separately. RLS-bypassing role or RLS disabled is
-- required, so user-defined RLS policy functions are not evaluated.
-- Results include function definitions, policy expressions, migration names
-- and aggregate business data, including database-supplied status strings.
-- Treat output as confidential; do not share or paste it into public systems.
-- PASS/PRESENT are metadata observations, not permission to deploy.
-- REVIEW, FAIL, MISSING, UNKNOWN, or existing later-stage objects require
-- investigation. A ledger entry is not proof of matching installed definitions.
-- Foundation and caller hotfix are STAGING-only; separate LIVE approval and
-- an audited target-specific migration plan are required.
-- Dependency order for review only: account/security baseline, repair phase 1
-- 20261104020000, repair product selection 20261105010000, Foundation
-- 20261105020000, caller hotfix 20261105021000, bulk safety 20261116060000.
-- Do not apply this list blindly: the first four application migrations are
-- STAGING-only and LIVE may need separately designed prerequisite adaptations.
-- Before release resolve duplicate parts, unexpected definitions or direct
-- inventory writes, and pending inspections; inventory products require
-- explicit owner/admin classification, not automatic bulk classification.

-- 1. Server, identity, roles, and migration history. No project ID is inferred.
SELECT pg_catalog.current_database() AS database_name, current_user AS inspecting_role,
       pg_catalog.current_setting('server_version') AS postgres_version,
       pg_catalog.current_setting('server_version_num')::integer >= 170000 AS postgres_17_or_newer,
       pg_catalog.current_schemas(true) AS effective_search_path,
       (pg_catalog.current_schemas(true))[1] = 'pg_catalog' AS trusted_search_path_for_scans,
       pg_catalog.has_function_privilege(
         pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'),
         'EXECUTE') AS can_use_query_to_xml,
       r.rolsuper, r.rolbypassrls,
       pg_catalog.to_regclass('supabase_migrations.schema_migrations') IS NOT NULL AS migration_ledger_present,
       'Project ref must be verified in the dashboard' AS target_verification
FROM pg_catalog.pg_roles r WHERE r.rolname = current_user;

WITH ledger AS (
  SELECT c.oid, c.relkind, c.relrowsecurity,
         EXISTS (SELECT 1 FROM pg_catalog.pg_inherits i WHERE i.inhparent = c.oid) AS has_children,
         EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
                 WHERE a.attrelid = c.oid AND a.attname = 'version'
                   AND a.attnum > 0 AND NOT a.attisdropped
                   AND a.atttypid IN ('text'::pg_catalog.regtype, 'character varying'::pg_catalog.regtype)) AS has_version,
         EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
                 WHERE a.attrelid = c.oid AND a.attname = 'name'
                   AND a.attnum > 0 AND NOT a.attisdropped
                   AND a.atttypid IN ('text'::pg_catalog.regtype, 'character varying'::pg_catalog.regtype)) AS has_name
  FROM (SELECT pg_catalog.to_regclass('supabase_migrations.schema_migrations') AS oid) t
  LEFT JOIN pg_catalog.pg_class c ON c.oid = t.oid
)
SELECT CASE WHEN oid IS NULL THEN 'UNKNOWN: ledger missing'
            WHEN (pg_catalog.current_schemas(true))[1] <> 'pg_catalog' THEN 'UNKNOWN: untrusted search path'
            WHEN NOT coalesce(pg_catalog.has_function_privilege(
              pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'), 'EXECUTE'), false)
              THEN 'UNKNOWN: query_to_xml unavailable or no EXECUTE privilege'
            WHEN relkind <> 'r' OR has_children THEN 'UNKNOWN: partitioned, inherited or non-table ledger'
            WHEN NOT has_version THEN 'UNKNOWN: unexpected ledger schema'
            WHEN NOT pg_catalog.has_table_privilege(oid, 'SELECT') THEN 'UNKNOWN: no SELECT privilege'
            WHEN NOT pg_catalog.has_schema_privilege('supabase_migrations', 'USAGE') THEN 'UNKNOWN: no schema USAGE'
            WHEN relrowsecurity AND NOT (SELECT rolsuper OR rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = current_user)
              THEN 'UNKNOWN: RLS may hide ledger rows'
            ELSE 'OBSERVED: review all versions and compare installed definitions' END AS status,
       CASE WHEN oid IS NOT NULL AND relkind = 'r' AND NOT has_children AND has_version
                  AND (pg_catalog.current_schemas(true))[1] = 'pg_catalog'
                  AND coalesce(pg_catalog.has_function_privilege(
                    pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'), 'EXECUTE'), false)
                  AND pg_catalog.has_table_privilege(oid, 'SELECT')
                  AND pg_catalog.has_schema_privilege('supabase_migrations', 'USAGE')
                  AND (NOT relrowsecurity OR (SELECT rolsuper OR rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = current_user))
            THEN pg_catalog.query_to_xml(
              CASE WHEN has_name
                   THEN 'SELECT version::pg_catalog.text, name::pg_catalog.text FROM supabase_migrations.schema_migrations ORDER BY version::pg_catalog.text'
                   ELSE 'SELECT version::pg_catalog.text FROM supabase_migrations.schema_migrations ORDER BY version::pg_catalog.text' END,
              false, true, '')::text END AS migration_history_xml
FROM ledger;

-- 2. Baseline dependencies and later-stage conflicts.
-- PRESENT for later-stage objects means inspect history and definitions; do
-- not replay a create-only migration. Missing repair objects may be expected
-- before their separately approved prerequisite migrations.
WITH expected(schema_name, relation_name, stage) AS (VALUES
 ('auth','users','baseline'), ('public','profiles','baseline'),
 ('public','products','baseline'), ('public','customers','baseline'),
 ('public','projects','baseline'), ('public','quotes','baseline'),
 ('public','quote_status_history','approval prerequisite'),
 ('public','quote_settings','approval prerequisite'),
 ('public','quotation_email_log','approval prerequisite'),
 ('public','estimate_number_settings','approval prerequisite'),
 ('public','shift_schedule_settings','approval prerequisite'),
 ('public','shift_schedule_time_zone_history','approval prerequisite'),
 ('public','shift_schedule_templates','approval prerequisite'),
 ('public','shift_schedule_instances','approval prerequisite'),
 ('public','employee_shift_default_history','approval prerequisite'),
 ('public','shift_assignment_override_history','approval prerequisite'),
 ('public','inventory','baseline'), ('public','stock_movements','baseline'),
 ('public','shift_reports','baseline'), ('public','shift_alert_settings','baseline'),
 ('public','shift_alerts','baseline'), ('public','shift_alert_reads','baseline'),
 ('quote_studio_account_private','account_approvals','approval'),
 ('quote_studio_account_private','account_approval_audit','approval'),
 ('public','device_repairs','repair phase 1'),
 ('public','device_repairs_repair_number_seq','repair phase 1'),
 ('public','repair_records','repair phase 1 conflict'),
 ('public','vfd_repair_reports','repair phase 1 conflict'),
 ('public','products_part_normalized_key','repair selection'),
 ('public','inventory_condition_balances','foundation'),
 ('public','inventory_condition_movements','foundation'),
 ('public','inventory_repair_returns','foundation'),
 ('public','inventory_units','foundation'),
 ('public','inventory_issue_destinations','foundation'),
 ('public','inventory_installations','foundation'),
 ('public','inventory_product_tracking','bulk safety')
)
SELECT e.stage, e.schema_name, e.relation_name,
       CASE WHEN c.oid IS NULL THEN 'MISSING'
            WHEN e.stage LIKE '%conflict' THEN 'REVIEW: conflicting object'
            ELSE 'PRESENT: inspect compatibility' END AS status,
       c.relkind, pg_catalog.pg_get_userbyid(c.relowner) AS owner,
       c.relrowsecurity AS rls_enabled, c.relforcerowsecurity AS force_rls,
       CASE WHEN c.oid IS NOT NULL AND c.relkind IN ('r','p')
            THEN pg_catalog.has_table_privilege(c.oid, 'SELECT') END AS current_user_can_select
FROM expected e
LEFT JOIN pg_catalog.pg_namespace n ON n.nspname = e.schema_name
LEFT JOIN pg_catalog.pg_class c ON c.relnamespace = n.oid AND c.relname = e.relation_name
ORDER BY e.stage, e.schema_name, e.relation_name;

-- Columns required by the core foundation/compatibility path plus additions
-- which conflict with repair-selection CREATE operations if already present.
WITH expected(table_name, column_name, expected_type, stage) AS (VALUES
 ('profiles','id','uuid','baseline'), ('profiles','role','text','baseline'),
 ('products','id','uuid','baseline'), ('products','part','text','baseline'),
 ('products','active','boolean','baseline'), ('products','description','text','baseline'),
 ('products','category','text','baseline'), ('products','subcategory','text','baseline'),
 ('products','manufacturer','text','repair selection'),
 ('customers','id','uuid','baseline'), ('customers','name','text','baseline'),
 ('projects','id','uuid','baseline'), ('projects','name','text','baseline'),
 ('quotes','id','uuid','baseline'), ('inventory','product_id','uuid','baseline'),
 ('inventory','qty','integer','baseline'), ('inventory','avg_cost','numeric','baseline'),
 ('inventory','reorder_level','integer','baseline'),
 ('stock_movements','id','uuid','baseline'), ('stock_movements','product_id','uuid','baseline'),
 ('stock_movements','movement_type','text','baseline'), ('stock_movements','delta','integer','baseline'),
 ('stock_movements','qty_after','integer','baseline'), ('stock_movements','unit_cost','numeric','baseline'),
 ('stock_movements','avg_cost_after','numeric','baseline'), ('stock_movements','reference','text','baseline'),
 ('stock_movements','notes','text','baseline'), ('stock_movements','actor','uuid','baseline'),
 ('stock_movements','created_at','timestamp with time zone','baseline'),
 ('shift_reports','id','uuid','baseline'), ('shift_reports','created_by','uuid','baseline'),
 ('shift_reports','status','text','baseline'), ('shift_reports','tasks','jsonb','baseline'),
 ('shift_reports','shift_name','text','baseline'), ('shift_reports','submitted_by','uuid','baseline'),
 ('shift_reports','submitted_at','timestamp with time zone','baseline'),
 ('shift_alert_settings','id','smallint','baseline'), ('shift_alert_settings','recipient_roles','ARRAY','baseline'),
 ('shift_alerts','report_id','uuid','baseline'), ('shift_alerts','task_index','integer','baseline'),
 ('shift_alerts','recipient_role','text','baseline'), ('shift_alerts','task_title','text','baseline'),
 ('shift_alerts','handoff_note','text','baseline'),
 ('shift_alert_reads','alert_id','uuid','baseline'), ('shift_alert_reads','user_id','uuid','baseline'),
 ('device_repairs','id','uuid','repair phase 1'), ('device_repairs','status','text','repair phase 1'),
 ('device_repairs','repair_number','text','repair phase 1'),
 ('device_repairs','product_id','uuid','repair selection'),
 ('device_repairs','product_description','text','repair selection'),
 ('device_repairs','product_category','text','repair selection'),
 ('device_repairs','product_subcategory','text','repair selection'),
 ('inventory_condition_balances','product_id','uuid','foundation'),
 ('inventory_condition_balances','condition','text','foundation'),
 ('inventory_condition_balances','qty','integer','foundation'),
 ('inventory_condition_balances','avg_cost','numeric','foundation'),
 ('inventory_condition_balances','cost_status','text','foundation'),
 ('inventory_repair_returns','inspection_status','text','foundation'),
 ('inventory_units','product_id','uuid','foundation'),
 ('inventory_units','serial_number','text','foundation')
)
SELECT e.stage, e.table_name, e.column_name, e.expected_type,
       c.data_type AS actual_type, c.udt_name, c.is_nullable, c.column_default,
       CASE WHEN c.column_name IS NULL THEN 'UNKNOWN: missing or not visible to current role'
            WHEN c.data_type <> e.expected_type THEN 'REVIEW: type differs'
            ELSE 'PRESENT: review constraints and stage' END AS status
FROM expected e LEFT JOIN information_schema.columns c
  ON c.table_schema = 'public' AND c.table_name = e.table_name AND c.column_name = e.column_name
ORDER BY e.stage, e.table_name, e.column_name;

-- Constraints, indexes and triggers require manual comparison with migrations.
SELECT n.nspname AS schema_name, c.relname AS table_name, con.conname,
       con.contype, pg_catalog.pg_get_constraintdef(con.oid, true) AS definition
FROM pg_catalog.pg_constraint con
JOIN pg_catalog.pg_class c ON c.oid = con.conrelid
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relname IN
 ('profiles','products','inventory','stock_movements','shift_reports','device_repairs',
  'inventory_condition_balances','inventory_condition_movements','inventory_repair_returns','inventory_units')
ORDER BY c.relname, con.conname;

SELECT n.nspname AS schema_name, c.relname AS table_name, t.tgname,
       t.tgenabled, pg_catalog.pg_get_triggerdef(t.oid, true) AS definition
FROM pg_catalog.pg_trigger t
JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
WHERE NOT t.tgisinternal AND n.nspname IN ('public','auth')
  AND c.relname IN ('users','profiles','products','inventory','stock_movements',
                    'shift_reports','device_repairs','inventory_units')
ORDER BY n.nspname, c.relname, t.tgname;

SELECT schemaname, tablename, indexname, indexdef
FROM pg_catalog.pg_indexes
WHERE schemaname = 'public' AND tablename IN ('products','device_repairs','inventory',
 'stock_movements','inventory_condition_balances','inventory_condition_movements','inventory_units')
ORDER BY tablename, indexname;

-- 3. Exact function identities, owners, configuration, body hashes and ACLs.
-- Compare normalized SHA-256 against the listed expected Foundation/hotfix
-- hashes; missing or changed functions are not automatically safe to install.
WITH expected(signature, stage, expected_hash) AS (VALUES
 ('auth.uid()','baseline',NULL),
 ('public.is_admin()','baseline',NULL),
 ('public.profile_role_write_guard()','approval prerequisite',NULL),
 ('public.manage_profile(uuid,text,text)','approval prerequisite',NULL),
 ('public.save_estimate_number_settings(text,integer)','approval prerequisite',NULL),
 ('public.save_shift_alert_settings(text[])','approval prerequisite',NULL),
 ('public.record_stock_movement(uuid,text,integer,numeric,text,text)','legacy caller after hotfix','18dc66cb2dad07bbdf7c2f9e6bb3f26536cf2546e312e91afd8375a05983f945'),
 ('public.submit_shift_report(uuid)','shift caller after hotfix','1affe2e97ffb9c910bc6c74beb9d88b22fb6a56c2de156d5ead55ef3aa2cf843'),
 ('public.create_shift_alerts_for_submitted_report()','baseline',NULL),
 ('quote_studio_account_private.is_account_approved()','approval',NULL),
 ('quote_studio_account_private.require_account_approved()','approval',NULL),
 ('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)','foundation six-argument helper','4a14b766e85ee4bd1404df25dd1c8f2e5eab4228ce53ed888b695e8971268192'),
 ('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)','foundation seven-argument helper','91f1c14dd5b4307f48828608aa54826ad8747b5609c76583b0d01470aa3831bd'),
 ('quote_studio_inventory_private.record_stock_movement_compat(uuid,text,integer,numeric,text,text)','bulk safety renamed helper',NULL),
 ('quote_studio_inventory_private.apply_condition_movement(uuid,text,text,integer,numeric,text,text,text,uuid,uuid,uuid)','foundation helper','7e2741d80679be350dc5929a9bd87b05764c77db3698707f4c74339b4ffadf13'),
 ('public.device_repairs_guard()','repair phase 1',NULL),
 ('public.create_product_for_repair(text,text,text,text,text)','repair selection',NULL),
 ('public.record_condition_stock_movement(uuid,text,text,integer,numeric,text,text,text)','foundation','57c6891c49345dda1a88339f1025a30a111d4603ebbd202f4b9e1759b1906416'),
 ('public.record_condition_stock_issue(uuid,text,integer,text,text,text,uuid,uuid,text,text,text)','foundation','6914de5346c27ad4b294ac0084491399af4b887696d0875bc125c55464391f4c'),
 ('public.transfer_condition_stock(uuid,text,text,integer,text,text)','foundation deferred',NULL),
 ('public.record_serialized_condition_receipt(uuid,text,text,numeric,text,text)','foundation deferred',NULL),
 ('public.record_serialized_condition_issue(uuid,text,text,text,uuid,uuid,text,text,text)','foundation deferred',NULL),
 ('public.receive_repair_inventory(uuid)','foundation deferred',NULL),
 ('public.set_repair_inventory_inspection(uuid,text,text)','foundation deferred',NULL),
 ('quote_studio_inventory_private.require_bulk_product(uuid)','bulk safety',NULL),
 ('quote_studio_inventory_private.guard_serial_unit()','bulk safety',NULL),
 ('public.set_inventory_product_tracking(uuid,text)','bulk safety',NULL)
), details AS (
 SELECT e.*, p.oid, p.prokind, p.proowner, p.prosecdef, p.provolatile, p.proparallel,
        p.pronargdefaults, p.proconfig, p.proacl, l.lanname,
        CASE WHEN p.oid IS NOT NULL THEN pg_catalog.encode(pg_catalog.sha256(
          pg_catalog.convert_to(pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex') END AS actual_hash
 FROM expected e LEFT JOIN pg_catalog.pg_proc p ON p.oid = pg_catalog.to_regprocedure(e.signature)
 LEFT JOIN pg_catalog.pg_language l ON l.oid = p.prolang
)
SELECT stage, signature, CASE WHEN oid IS NULL THEN 'MISSING'
       WHEN prokind <> 'f' THEN 'REVIEW: object is not a function'
       WHEN expected_hash IS NULL THEN 'PRESENT: manual review'
       WHEN actual_hash = expected_hash THEN 'HASH MATCH: review properties'
       ELSE 'HASH DIFFERS: review stage and definition' END AS status,
       pg_catalog.pg_get_userbyid(proowner) AS owner, prokind, lanname, prosecdef, provolatile, proparallel,
       pronargdefaults, proconfig, proacl, actual_hash, expected_hash,
       CASE WHEN prokind IN ('f','p','w') THEN pg_catalog.pg_get_functiondef(oid) END AS definition
FROM details ORDER BY stage, signature;

WITH functions AS (
 SELECT p.oid, n.nspname, p.proname
 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname IN ('public','quote_studio_inventory_private','quote_studio_account_private')
   AND (p.proname IN ('record_stock_movement','record_stock_movement_compat',
     'apply_condition_movement','submit_shift_report','record_condition_stock_movement',
     'record_condition_stock_issue','set_inventory_product_tracking','transfer_condition_stock',
     'record_serialized_condition_receipt','record_serialized_condition_issue',
     'receive_repair_inventory','set_repair_inventory_inspection','require_bulk_product',
     'guard_serial_unit','is_account_approved','require_account_approved'))
), roles AS (SELECT oid, rolname FROM pg_catalog.pg_roles
             WHERE rolname IN ('postgres','anon','authenticated','service_role'))
SELECT f.oid::pg_catalog.regprocedure AS signature, r.rolname,
       pg_catalog.has_function_privilege(r.oid, f.oid, 'EXECUTE') AS effective_execute
FROM functions f CROSS JOIN roles r ORDER BY f.oid::pg_catalog.regprocedure::text, r.rolname;

SELECT n.nspname, p.proname, p.oid::pg_catalog.regprocedure AS signature,
       d.classid::pg_catalog.regclass AS dependent_catalog,
       pg_catalog.pg_describe_object(d.classid, d.objid, d.objsubid) AS dependent_object,
       d.deptype
FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
LEFT JOIN pg_catalog.pg_depend d ON d.refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
  AND d.refobjid = p.oid AND d.deptype = 'n'
WHERE n.nspname = 'quote_studio_inventory_private' AND p.proname = 'record_stock_movement'
ORDER BY 3, 5;

-- PostgreSQL does not track PL/pgSQL textual calls as dependencies. This scan
-- mirrors the bulk-safety migration's conservative caller check.
SELECT p.oid::pg_catalog.regprocedure AS caller,
       pg_catalog.pg_get_userbyid(p.proowner) AS owner,
       CASE WHEN p.oid IN (
         pg_catalog.to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'),
         pg_catalog.to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)'),
         pg_catalog.to_regprocedure('public.submit_shift_report(uuid)'),
         pg_catalog.to_regprocedure('public.record_condition_stock_issue(uuid,text,integer,text,text,text,uuid,uuid,text,text,text)')
       ) THEN 'expected by bulk preflight' ELSE 'REVIEW: additional caller' END AS status
FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname NOT IN ('pg_catalog','information_schema')
  AND p.prosrc ~* 'quote_studio_inventory_private[[:space:]]*[.][[:space:]]*record_stock_movement[[:space:]]*[(]'
ORDER BY 1;

-- Expanded ACLs show PUBLIC explicitly (grantee 0), including default ACLs.
SELECT n.nspname AS schema_name, p.oid::pg_catalog.regprocedure AS signature,
       CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(a.grantee) END AS grantee,
       a.privilege_type, a.is_grantable
FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
CROSS JOIN LATERAL pg_catalog.aclexplode(coalesce(p.proacl,pg_catalog.acldefault('f',p.proowner))) a
WHERE n.nspname IN ('quote_studio_inventory_private','quote_studio_account_private')
   OR (n.nspname = 'public' AND p.proname IN ('record_stock_movement','submit_shift_report',
      'record_condition_stock_movement','record_condition_stock_issue','set_inventory_product_tracking',
      'transfer_condition_stock','record_serialized_condition_receipt','record_serialized_condition_issue',
      'receive_repair_inventory','set_repair_inventory_inspection','device_repairs_guard',
      'create_product_for_repair'))
ORDER BY 1, 2, 3;

WITH expected(role_name) AS (VALUES ('postgres'),('anon'),('authenticated'),('service_role'))
SELECT e.role_name, CASE WHEN r.oid IS NULL THEN 'MISSING' ELSE 'PRESENT' END AS status,
       r.rolsuper, r.rolbypassrls, r.rolinherit
FROM expected e LEFT JOIN pg_catalog.pg_roles r ON r.rolname = e.role_name ORDER BY e.role_name;

-- The account-approval migration checks exactly 21 public tables with RLS,
-- and a specific set of authenticated-callable SECURITY DEFINER functions.
-- Compare identities with its manifest, not just counts; later migrations
-- legitimately add objects and mean that the migration must not be replayed.
SELECT count(*) AS public_table_count,
       count(*) FILTER (WHERE NOT c.relrowsecurity) AS tables_without_rls
FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind IN ('r','p');

SELECT p.oid::pg_catalog.regprocedure AS signature, pg_catalog.pg_get_userbyid(p.proowner) AS owner,
       p.proconfig, p.proacl
FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
JOIN pg_catalog.pg_roles r ON r.rolname = 'authenticated'
WHERE n.nspname = 'public' AND p.prokind = 'f' AND p.prosecdef
  AND p.prorettype <> 'trigger'::pg_catalog.regtype
  AND pg_catalog.has_function_privilege(r.oid,p.oid,'EXECUTE')
ORDER BY 1;

SELECT n.nspname, pg_catalog.pg_get_userbyid(n.nspowner) AS owner, n.nspacl,
       r.rolname, pg_catalog.has_schema_privilege(r.oid,n.oid,'USAGE') AS can_use,
       pg_catalog.has_schema_privilege(r.oid,n.oid,'CREATE') AS can_create
FROM pg_catalog.pg_namespace n CROSS JOIN pg_catalog.pg_roles r
WHERE n.nspname IN ('public','auth','quote_studio_inventory_private','quote_studio_account_private')
  AND r.rolname IN ('anon','authenticated','service_role','postgres')
ORDER BY n.nspname, r.rolname;

-- List policies and effective table privileges; permissive policies and
-- inherited grants need manual review. No access is assumed from names alone.
SELECT n.nspname AS schema_name, c.relname AS table_name, p.polname,
       p.polpermissive, p.polcmd, p.polroles,
       pg_catalog.pg_get_expr(p.polqual, p.polrelid) AS using_expression,
       pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid) AS check_expression
FROM pg_catalog.pg_policy p JOIN pg_catalog.pg_class c ON c.oid = p.polrelid
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
WHERE (n.nspname = 'public' AND c.relname IN
 ('profiles','products','quotes','inventory','stock_movements','shift_reports',
  'device_repairs','inventory_condition_balances','inventory_condition_movements',
  'inventory_repair_returns','inventory_units','inventory_issue_destinations',
  'inventory_installations','inventory_product_tracking'))
ORDER BY c.relname, p.polname;

WITH roles AS (SELECT oid, rolname FROM pg_catalog.pg_roles
               WHERE rolname IN ('anon','authenticated','service_role'))
SELECT c.relname AS table_name, r.rolname,
       pg_catalog.has_table_privilege(r.oid,c.oid,'SELECT') AS can_select,
       pg_catalog.has_table_privilege(r.oid,c.oid,'INSERT') AS can_insert,
       pg_catalog.has_table_privilege(r.oid,c.oid,'UPDATE') AS can_update,
       pg_catalog.has_table_privilege(r.oid,c.oid,'DELETE') AS can_delete,
       pg_catalog.has_table_privilege(r.oid,c.oid,'TRUNCATE') AS can_truncate,
       c.relacl AS direct_acl
FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
CROSS JOIN roles r WHERE n.nspname = 'public' AND c.relkind IN ('r','p')
 AND c.relname IN ('products','quotes','inventory','stock_movements','shift_reports',
 'device_repairs','inventory_condition_balances','inventory_condition_movements',
 'inventory_repair_returns','inventory_units','inventory_product_tracking')
ORDER BY c.relname, r.rolname;

-- 4. Exact row counts. Only fixed public table names are passed to format.
-- SQL Editor's row limit does not truncate aggregate counts.
WITH expected(table_name) AS (VALUES ('quotes'),('products'),('inventory'),
 ('stock_movements'),('shift_reports'),('device_repairs'),('repair_records'),
 ('vfd_repair_reports'),('inventory_repair_returns'),('inventory_units')),
 relations AS (
 SELECT e.table_name, c.oid, c.relkind, c.relrowsecurity,
        EXISTS (SELECT 1 FROM pg_catalog.pg_inherits i WHERE i.inhparent = c.oid) AS has_children
 FROM expected e LEFT JOIN pg_catalog.pg_class c
   ON c.oid = pg_catalog.to_regclass('public.' || e.table_name)
)
SELECT table_name,
 CASE WHEN oid IS NULL THEN 'UNKNOWN: table missing'
      WHEN (pg_catalog.current_schemas(true))[1] <> 'pg_catalog' THEN 'UNKNOWN: untrusted search path'
      WHEN NOT coalesce(pg_catalog.has_function_privilege(
        pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'), 'EXECUTE'), false)
        THEN 'UNKNOWN: query_to_xml unavailable or no EXECUTE privilege'
      WHEN relkind <> 'r' OR has_children THEN 'UNKNOWN: partitioned, inherited or non-table relation'
      WHEN NOT pg_catalog.has_table_privilege(oid,'SELECT') THEN 'UNKNOWN: no SELECT'
      WHEN NOT pg_catalog.has_schema_privilege('public','USAGE') THEN 'UNKNOWN: no schema USAGE'
      WHEN relrowsecurity AND NOT (SELECT rolsuper OR rolbypassrls
                                     FROM pg_catalog.pg_roles WHERE rolname = current_user)
        THEN 'UNKNOWN: RLS may hide rows'
      ELSE 'OBSERVED' END AS status,
 CASE WHEN oid IS NOT NULL AND relkind = 'r' AND NOT has_children
       AND (pg_catalog.current_schemas(true))[1] = 'pg_catalog'
       AND coalesce(pg_catalog.has_function_privilege(
         pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'), 'EXECUTE'), false)
       AND pg_catalog.has_table_privilege(oid,'SELECT')
       AND pg_catalog.has_schema_privilege('public','USAGE')
       AND (NOT relrowsecurity OR (SELECT rolsuper OR rolbypassrls
                                    FROM pg_catalog.pg_roles WHERE rolname = current_user))
      THEN pg_catalog.query_to_xml(
        pg_catalog.format('SELECT pg_catalog.count(*) AS row_count FROM public.%I', table_name),
        false, true, '')::text END AS exact_count_xml
FROM relations ORDER BY table_name;

-- 5. Guarded aggregate data checks. Optional tables or columns produce UNKNOWN.
-- Legacy zero-cost positive stock is ambiguous, not a verified zero cost.
WITH checks(check_name, table_name, columns_needed, query_text) AS (VALUES
 ('legacy inventory and cost', 'inventory', ARRAY['qty:integer','avg_cost:numeric'],
  'SELECT pg_catalog.count(*) AS rows, coalesce(pg_catalog.sum(qty),0) AS units, pg_catalog.count(*) FILTER (WHERE qty < 0 OR qty IS NULL) AS invalid_quantity_rows, pg_catalog.count(*) FILTER (WHERE avg_cost IS NULL OR avg_cost < 0) AS invalid_cost_rows, pg_catalog.count(*) FILTER (WHERE qty > 0 AND (avg_cost IS NULL OR avg_cost = 0)) AS positive_unknown_or_zero_cost_rows, pg_catalog.sum(qty * avg_cost) AS recorded_value_not_verified FROM public.inventory'),
 ('normalized part duplicates', 'products', ARRAY['part:text'],
  'SELECT pg_catalog.count(*) AS duplicate_groups, coalesce(pg_catalog.sum(n),0) AS rows_in_duplicate_groups FROM (SELECT pg_catalog.count(*) AS n FROM public.products GROUP BY pg_catalog.lower(pg_catalog.btrim(part)) HAVING pg_catalog.count(*) > 1) d'),
 ('condition balances and cost statuses', 'inventory_condition_balances', ARRAY['condition:text','qty:integer','avg_cost:numeric','cost_status:text'],
  'SELECT condition, cost_status, pg_catalog.count(*) AS rows, coalesce(pg_catalog.sum(qty),0) AS units, pg_catalog.count(*) FILTER (WHERE qty > 0 AND (cost_status IS DISTINCT FROM ''verified'' OR avg_cost IS NULL)) AS positive_unvalued_rows FROM public.inventory_condition_balances GROUP BY condition, cost_status ORDER BY condition, cost_status'),
 ('pending inspections', 'inventory_repair_returns', ARRAY['inspection_status:text'],
  'SELECT pg_catalog.count(*) AS pending_count FROM public.inventory_repair_returns WHERE inspection_status = ''pending'''),
 ('repair status counts', 'device_repairs', ARRAY['status:text'],
  'SELECT status, pg_catalog.count(*) AS rows FROM public.device_repairs GROUP BY status ORDER BY status'),
 ('product tracking classifications', 'inventory_product_tracking', ARRAY['tracking_mode:text'],
  'SELECT tracking_mode, pg_catalog.count(*) AS rows FROM public.inventory_product_tracking GROUP BY tracking_mode ORDER BY tracking_mode')
), resolved AS (
 SELECT q.*, c.oid, c.relkind, c.relrowsecurity,
   EXISTS (SELECT 1 FROM pg_catalog.pg_inherits i WHERE i.inhparent = c.oid) AS has_children,
   NOT EXISTS (
     SELECT 1 FROM unnest(q.columns_needed) AS required(name)
     WHERE NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = c.oid AND a.attname = split_part(required.name, ':', 1)
         AND a.atttypid = pg_catalog.to_regtype(split_part(required.name, ':', 2))
         AND a.attnum > 0 AND NOT a.attisdropped)
   ) AS columns_present
 FROM checks q LEFT JOIN pg_catalog.pg_class c
   ON c.oid = pg_catalog.to_regclass('public.' || q.table_name)
)
SELECT check_name,
 CASE WHEN oid IS NULL THEN 'UNKNOWN: table missing'
      WHEN (pg_catalog.current_schemas(true))[1] <> 'pg_catalog' THEN 'UNKNOWN: untrusted search path'
      WHEN NOT coalesce(pg_catalog.has_function_privilege(
        pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'), 'EXECUTE'), false)
        THEN 'UNKNOWN: query_to_xml unavailable or no EXECUTE privilege'
      WHEN relkind <> 'r' OR has_children THEN 'UNKNOWN: partitioned, inherited or non-table relation'
      WHEN NOT columns_present THEN 'UNKNOWN: required columns missing or incompatible'
      WHEN NOT pg_catalog.has_table_privilege(oid,'SELECT') THEN 'UNKNOWN: no SELECT'
      WHEN NOT pg_catalog.has_schema_privilege('public','USAGE') THEN 'UNKNOWN: no schema USAGE'
      WHEN relrowsecurity AND NOT (SELECT rolsuper OR rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = current_user)
        THEN 'UNKNOWN: RLS may hide rows'
      ELSE 'OBSERVED: review aggregate values' END AS status,
 CASE WHEN oid IS NOT NULL AND relkind = 'r' AND NOT has_children AND columns_present
       AND (pg_catalog.current_schemas(true))[1] = 'pg_catalog'
       AND coalesce(pg_catalog.has_function_privilege(
         pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'), 'EXECUTE'), false)
       AND pg_catalog.has_table_privilege(oid,'SELECT')
       AND pg_catalog.has_schema_privilege('public','USAGE')
       AND (NOT relrowsecurity OR (SELECT rolsuper OR rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = current_user))
      THEN pg_catalog.query_to_xml(query_text, false, true, '')::text END AS result_xml
FROM resolved ORDER BY check_name;

-- Only after the tracking table exists: distinguish unclassified products from
-- bulk and serialized. Never infer classification from quantity or cost.
WITH relations AS (
 SELECT pg_catalog.to_regclass('public.products') AS products_oid,
        pg_catalog.to_regclass('public.inventory_product_tracking') AS tracking_oid
), checked AS (
 SELECT r.*,
   (SELECT count(*) = 2 AND bool_and(c.relkind = 'r'
       AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_inherits i WHERE i.inhparent = c.oid)
       AND pg_catalog.has_table_privilege(c.oid,'SELECT')
       AND (NOT c.relrowsecurity OR (SELECT rolsuper OR rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = current_user)))
    FROM pg_catalog.pg_class c WHERE c.oid IN (r.products_oid,r.tracking_oid)) AS readable,
   EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a WHERE a.attrelid = r.products_oid
           AND a.attname = 'id' AND a.atttypid = 'uuid'::pg_catalog.regtype AND a.attnum > 0 AND NOT a.attisdropped)
   AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a WHERE a.attrelid = r.tracking_oid
           AND a.attname = 'product_id' AND a.atttypid = 'uuid'::pg_catalog.regtype AND a.attnum > 0 AND NOT a.attisdropped)
      AS compatible
 FROM relations r
)
SELECT CASE WHEN products_oid IS NULL OR tracking_oid IS NULL
              THEN 'UNKNOWN: products or tracking table missing'
            WHEN (pg_catalog.current_schemas(true))[1] <> 'pg_catalog'
              OR NOT coalesce(pg_catalog.has_function_privilege(
                pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'), 'EXECUTE'), false)
              OR NOT pg_catalog.has_schema_privilege('public','USAGE') OR NOT readable OR NOT compatible
              THEN 'UNKNOWN: search path, relation type, privileges, RLS or columns prevent reliable count'
            ELSE 'OBSERVED: unclassified products cannot use bulk operations' END AS status,
       CASE WHEN products_oid IS NOT NULL AND tracking_oid IS NOT NULL
                  AND (pg_catalog.current_schemas(true))[1] = 'pg_catalog'
                  AND coalesce(pg_catalog.has_function_privilege(
                    pg_catalog.to_regprocedure('pg_catalog.query_to_xml(text,boolean,boolean,text)'), 'EXECUTE'), false)
                  AND pg_catalog.has_schema_privilege('public','USAGE') AND readable AND compatible
            THEN pg_catalog.query_to_xml(
              'SELECT pg_catalog.count(*) AS unclassified_products FROM public.products p WHERE NOT EXISTS (SELECT 1 FROM public.inventory_product_tracking t WHERE t.product_id = p.id)',
              false, true, '')::text END AS result_xml
FROM checked;
