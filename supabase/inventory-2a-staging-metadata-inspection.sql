-- Quote Studio Inventory 2.0: STAGING metadata inspection only.
-- Target: bzejwackkozoqqrxfnrz
-- Run manually in the STAGING Supabase SQL Editor as a privileged database
-- administrator. Every statement below is read-only metadata or data inspection.
-- This script does not execute application RPCs and does not change sequences.

-- 1. Server identity and PostgreSQL version.
SELECT
  'server_identity' AS inspection,
  current_database() AS database_name,
  current_user AS database_user,
  session_user,
  version() AS postgres_version,
  current_setting('server_version_num') AS server_version_num,
  current_setting('search_path') AS search_path;

-- 2. Required table existence, ownership, RLS, and estimated row counts.
SELECT
  n.nspname AS schema_name,
  c.relname AS table_name,
  pg_get_userbyid(c.relowner) AS owner_name,
  c.relkind,
  c.reltuples::bigint AS estimated_row_count,
  c.relrowsecurity AS row_level_security_enabled,
  c.relforcerowsecurity AS row_level_security_forced
FROM pg_catalog.pg_class AS c
JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN (
    'products',
    'inventory',
    'stock_movements',
    'device_repairs',
    'customers',
    'projects',
    'shift_reports'
  )
ORDER BY c.relname;

-- 3. Required table columns, types, defaults, and nullability.
SELECT
  table_schema,
  table_name,
  ordinal_position,
  column_name,
  data_type,
  udt_schema,
  udt_name,
  is_nullable,
  column_default,
  character_maximum_length,
  numeric_precision,
  numeric_scale
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name IN (
    'products',
    'inventory',
    'stock_movements',
    'device_repairs',
    'customers',
    'projects',
    'shift_reports'
  )
ORDER BY table_name, ordinal_position;

-- 4. Required table constraints and foreign keys.
SELECT
  constraint_schema,
  table_name,
  constraint_name,
  constraint_type
FROM information_schema.table_constraints
WHERE table_schema = 'public'
  AND table_name IN (
    'products',
    'inventory',
    'stock_movements',
    'device_repairs',
    'customers',
    'projects',
    'shift_reports'
  )
ORDER BY table_name, constraint_type, constraint_name;

SELECT
  tc.table_name,
  tc.constraint_name,
  kcu.column_name,
  ccu.table_schema AS referenced_schema,
  ccu.table_name AS referenced_table,
  ccu.column_name AS referenced_column
FROM information_schema.table_constraints AS tc
JOIN information_schema.key_column_usage AS kcu
  ON kcu.constraint_schema = tc.constraint_schema
 AND kcu.constraint_name = tc.constraint_name
 AND kcu.table_name = tc.table_name
JOIN information_schema.constraint_column_usage AS ccu
  ON ccu.constraint_schema = tc.constraint_schema
 AND ccu.constraint_name = tc.constraint_name
WHERE tc.constraint_schema = 'public'
  AND tc.constraint_type = 'FOREIGN KEY'
  AND tc.table_name IN (
    'products',
    'inventory',
    'stock_movements',
    'device_repairs',
    'customers',
    'projects',
    'shift_reports'
  )
ORDER BY tc.table_name, tc.constraint_name, kcu.ordinal_position;

-- 5. Exact signatures, owners, security settings, and definitions for inventory
-- RPCs and the private inventory helpers. Definitions are returned as text only.
SELECT
  n.nspname AS routine_schema,
  p.proname AS routine_name,
  p.oid::regprocedure::text AS exact_signature,
  pg_get_function_identity_arguments(p.oid) AS identity_arguments,
  pg_get_function_result(p.oid) AS return_type,
  pg_get_userbyid(p.proowner) AS owner_name,
  p.prosecdef AS security_definer,
  p.proleakproof AS leakproof,
  p.provolatile AS volatility,
  p.proconfig AS function_settings,
  pg_get_functiondef(p.oid) AS definition
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
WHERE (n.nspname = 'public' AND p.proname IN (
    'record_stock_movement',
    'inventory_movement_actor_names',
    'set_reorder_level',
    'set_stock_movement_archived'
  ))
   OR (n.nspname = 'quote_studio_inventory_private')
ORDER BY n.nspname, p.proname, exact_signature;

-- 6. Shift-report submission function definition and direct catalog
-- dependencies. Dynamic SQL dependencies are additionally visible in prosrc.
SELECT
  n.nspname AS routine_schema,
  p.oid::regprocedure::text AS exact_signature,
  pg_get_functiondef(p.oid) AS definition
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN ('submit_shift_report', 'create_shift_alerts_for_submitted_report')
ORDER BY exact_signature;

SELECT
  dependent.oid::regprocedure::text AS dependent_function,
  referenced_ns.nspname AS referenced_schema,
  COALESCE(referenced_proc.oid::regprocedure::text, referenced_class.relname) AS referenced_object,
  dependency.deptype AS dependency_type
FROM pg_catalog.pg_depend AS dependency
JOIN pg_catalog.pg_proc AS dependent
  ON dependent.oid = dependency.objid
JOIN pg_catalog.pg_namespace AS dependent_ns
  ON dependent_ns.oid = dependent.pronamespace
LEFT JOIN pg_catalog.pg_proc AS referenced_proc
  ON referenced_proc.oid = dependency.refobjid
LEFT JOIN pg_catalog.pg_class AS referenced_class
  ON referenced_class.oid = dependency.refobjid
LEFT JOIN pg_catalog.pg_namespace AS referenced_ns
  ON referenced_ns.oid = COALESCE(referenced_proc.pronamespace, referenced_class.relnamespace)
WHERE dependent_ns.nspname = 'public'
  AND dependent.proname IN ('submit_shift_report', 'create_shift_alerts_for_submitted_report')
ORDER BY dependent_function, referenced_schema, referenced_object;

-- 7. Account-approval and authorization functions.
SELECT
  n.nspname AS routine_schema,
  p.proname AS routine_name,
  p.oid::regprocedure::text AS exact_signature,
  pg_get_userbyid(p.proowner) AS owner_name,
  p.prosecdef AS security_definer,
  p.proconfig AS function_settings,
  pg_get_functiondef(p.oid) AS definition
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
WHERE (n.nspname = 'quote_studio_account_private'
       AND p.proname IN ('is_account_approved', 'require_account_approved'))
   OR (n.nspname = 'public'
       AND p.proname IN (
         'is_account_approved',
         'is_admin',
         'record_stock_movement',
         'submit_shift_report'
       ))
ORDER BY n.nspname, p.proname, exact_signature;

-- 8. RLS status and policy definitions for existing Inventory 2.0
-- prerequisites and related workflow tables.
SELECT
  n.nspname AS schema_name,
  c.relname AS table_name,
  c.relrowsecurity AS row_level_security_enabled,
  c.relforcerowsecurity AS row_level_security_forced,
  policy.polname AS policy_name,
  CASE policy.polpermissive WHEN true THEN 'PERMISSIVE' ELSE 'RESTRICTIVE' END AS policy_mode,
  CASE policy.polcmd
    WHEN 'r' THEN 'SELECT'
    WHEN 'a' THEN 'INSERT'
    WHEN 'w' THEN 'UPDATE'
    WHEN 'd' THEN 'DELETE'
    WHEN '*' THEN 'ALL'
    ELSE policy.polcmd::text
  END AS command,
  ARRAY(
    SELECT pg_get_userbyid(role_oid)
    FROM unnest(policy.polroles) AS role_oid
  ) AS policy_roles,
  pg_get_expr(policy.polqual, policy.polrelid) AS using_expression,
  pg_get_expr(policy.polwithcheck, policy.polrelid) AS check_expression
FROM pg_catalog.pg_class AS c
JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
LEFT JOIN pg_catalog.pg_policy AS policy ON policy.polrelid = c.oid
WHERE n.nspname = 'public'
  AND c.relname IN (
    'products',
    'inventory',
    'stock_movements',
    'device_repairs',
    'customers',
    'projects',
    'shift_reports'
  )
ORDER BY c.relname, policy.polname;

-- 9. Effective table privileges for relevant application roles.
SELECT
  table_name,
  roles.rolname AS role_name,
  has_table_privilege(
    roles.rolname,
    table_oid,
    'SELECT'
  ) AS can_select,
  has_table_privilege(
    roles.rolname,
    table_oid,
    'INSERT'
  ) AS can_insert,
  has_table_privilege(
    roles.rolname,
    table_oid,
    'UPDATE'
  ) AS can_update,
  has_table_privilege(
    roles.rolname,
    table_oid,
    'DELETE'
  ) AS can_delete,
  has_table_privilege(
    roles.rolname,
    table_oid,
    'TRUNCATE'
  ) AS can_truncate
FROM (
  SELECT
    c.oid AS table_oid,
    c.relname AS table_name
  FROM (VALUES
    ('products'),
    ('inventory'),
    ('stock_movements'),
    ('device_repairs'),
    ('shift_reports')
  ) AS required_tables(table_name)
  JOIN pg_catalog.pg_class AS c ON c.relname = required_tables.table_name
  JOIN pg_catalog.pg_namespace AS n
    ON n.oid = c.relnamespace
   AND n.nspname = 'public'
) AS tables
CROSS JOIN pg_catalog.pg_roles AS roles
ORDER BY table_name, role_name;

-- 10. Effective function EXECUTE privileges for relevant application roles.
SELECT
  p.oid::regprocedure::text AS exact_signature,
  pg_get_userbyid(p.proowner) AS owner_name,
  roles.rolname AS role_name,
  has_function_privilege(roles.rolname, p.oid, 'EXECUTE') AS can_execute
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
CROSS JOIN pg_catalog.pg_roles AS roles
WHERE (n.nspname = 'public' AND p.proname IN (
    'record_stock_movement',
    'submit_shift_report',
    'inventory_movement_actor_names',
    'set_reorder_level',
    'set_stock_movement_archived'
  ))
   OR (n.nspname = 'quote_studio_inventory_private')
   OR (n.nspname = 'quote_studio_account_private'
       AND p.proname IN ('is_account_approved', 'require_account_approved'))
ORDER BY exact_signature, role_name;

-- 11. Migration-history availability. This does not query a relation that may
-- not exist, so it remains safe on projects without a standard ledger.
SELECT
  'migration_history_relation' AS inspection,
  CASE
    WHEN EXISTS (
      SELECT 1
      FROM pg_catalog.pg_namespace AS n
      JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
      WHERE n.nspname = 'supabase_migrations'
        AND c.relname = 'schema_migrations'
    )
    THEN 'available'
    ELSE 'not available'
  END AS availability,
  CASE
    WHEN EXISTS (
      SELECT 1
      FROM pg_catalog.pg_namespace AS n
      JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
      WHERE n.nspname = 'supabase_migrations'
        AND c.relname = 'schema_migrations'
    )
    THEN (
      SELECT c.oid::regclass
      FROM pg_catalog.pg_namespace AS n
      JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
      WHERE n.nspname = 'supabase_migrations'
        AND c.relname = 'schema_migrations'
    )
    ELSE NULL::regclass
  END AS relation_name,
  EXISTS (
    SELECT 1
    FROM pg_catalog.pg_namespace AS n
    WHERE n.nspname = 'supabase_migrations'
  ) AS schema_exists,
  EXISTS (
    SELECT 1
    FROM pg_catalog.pg_namespace AS n
    JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
    WHERE n.nspname = 'supabase_migrations'
      AND c.relname = 'schema_migrations'
  ) AS relation_exists,
  CASE
    WHEN EXISTS (
      SELECT 1
      FROM pg_catalog.pg_namespace AS n
      WHERE n.nspname = 'supabase_migrations'
    )
    THEN (
      SELECT COALESCE(
        has_schema_privilege(current_user, n.oid, 'USAGE'),
        false
      )
      FROM pg_catalog.pg_namespace AS n
      WHERE n.nspname = 'supabase_migrations'
    )
    ELSE false
  END AS current_user_can_use_schema;

-- If schema_exists and relation_exists are true above, inspect the relation
-- columns through pg_catalog before querying its rows. This script does not
-- directly reference the optional relation because it may not exist:
SELECT
  n.nspname AS schema_name,
  c.relname AS relation_name,
  a.attnum AS ordinal_position,
  a.attname AS column_name,
  pg_catalog.format_type(a.atttypid, a.atttypmod) AS data_type,
  NOT a.attnotnull AS is_nullable
FROM pg_catalog.pg_namespace AS n
JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
JOIN pg_catalog.pg_attribute AS a ON a.attrelid = c.oid
WHERE n.nspname = 'supabase_migrations'
  AND c.relname = 'schema_migrations'
  AND a.attnum > 0
  AND NOT a.attisdropped
ORDER BY a.attnum;

-- 12. Repair-number sequence state. pg_sequences reports metadata and current
-- state without calling nextval(), setval(), ALTER SEQUENCE, or changing it.
SELECT
  schemaname,
  sequencename,
  sequenceowner,
  data_type,
  start_value,
  min_value,
  max_value,
  increment_by,
  cycle,
  cache_size,
  last_value
FROM pg_catalog.pg_sequences
WHERE schemaname = 'public'
  AND sequencename = 'device_repairs_repair_number_seq';

-- 13. Pending Inventory 2.0 compatibility checks. Each row is a read-only
-- prerequisite result; no pending object is created or executed.
WITH required_objects(object_name, object_kind, present) AS (
  SELECT 'public.products', 'table', to_regclass('public.products') IS NOT NULL
  UNION ALL SELECT 'public.inventory', 'table', to_regclass('public.inventory') IS NOT NULL
  UNION ALL SELECT 'public.stock_movements', 'table', to_regclass('public.stock_movements') IS NOT NULL
  UNION ALL SELECT 'public.device_repairs', 'table', to_regclass('public.device_repairs') IS NOT NULL
  UNION ALL SELECT 'public.customers', 'table', to_regclass('public.customers') IS NOT NULL
  UNION ALL SELECT 'public.projects', 'table', to_regclass('public.projects') IS NOT NULL
  UNION ALL SELECT
    'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
    'function',
    to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)') IS NOT NULL
  UNION ALL SELECT
    'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)',
    'function',
    to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)') IS NOT NULL
  UNION ALL SELECT
    'quote_studio_account_private.is_account_approved()',
    'function',
    to_regprocedure('quote_studio_account_private.is_account_approved()') IS NOT NULL
), pending_objects(object_name, object_kind, present) AS (
  SELECT 'public.inventory_condition_balances', 'pending_table',
    to_regclass('public.inventory_condition_balances') IS NOT NULL
  UNION ALL SELECT 'public.inventory_condition_movements', 'pending_table',
    to_regclass('public.inventory_condition_movements') IS NOT NULL
  UNION ALL SELECT 'public.inventory_repair_returns', 'pending_table',
    to_regclass('public.inventory_repair_returns') IS NOT NULL
  UNION ALL SELECT 'public.inventory_units', 'pending_table',
    to_regclass('public.inventory_units') IS NOT NULL
  UNION ALL SELECT 'public.inventory_installations', 'pending_table',
    to_regclass('public.inventory_installations') IS NOT NULL
  UNION ALL SELECT 'public.inventory_issue_destinations', 'pending_table',
    to_regclass('public.inventory_issue_destinations') IS NOT NULL
  UNION ALL SELECT
    'public.record_condition_stock_movement(uuid,text,text,integer,numeric,text,text,text)',
    'pending_function',
    to_regprocedure('public.record_condition_stock_movement(uuid,text,text,integer,numeric,text,text,text)') IS NOT NULL
  UNION ALL SELECT
    'public.receive_repair_inventory(uuid)',
    'pending_function',
    to_regprocedure('public.receive_repair_inventory(uuid)') IS NOT NULL
  UNION ALL SELECT
    'public.set_repair_inventory_inspection(uuid,text,text)',
    'pending_function',
    to_regprocedure('public.set_repair_inventory_inspection(uuid,text,text)') IS NOT NULL
)
SELECT 'required_dependency' AS check_group, object_name, object_kind, present
FROM required_objects
UNION ALL
SELECT 'pending_object_already_present' AS check_group, object_name, object_kind, present
FROM pending_objects
ORDER BY check_group, object_kind, object_name;
