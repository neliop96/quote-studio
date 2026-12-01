-- Quote Studio Inventory 2.0: compact STAGING compatibility inspection.
-- Target: bzejwackkozoqqrxfnrz
-- Run only in the STAGING Supabase SQL Editor as a privileged administrator.
-- This script is read-only and intentionally returns one consolidated result set.
-- It does not execute application functions, change sequences, or inspect LIVE.
--
-- PASS means the observed metadata satisfies the stated Inventory 2.0
-- prerequisite. FAIL means a required prerequisite is absent or incompatible.
-- UNKNOWN means the database does not expose enough metadata to prove safety.

WITH
required_functions(signature_text, function_oid) AS (
  VALUES
    (
      'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
      to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)')
    ),
    (
      'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)',
      to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)')
    ),
    (
      'quote_studio_account_private.is_account_approved()',
      to_regprocedure('quote_studio_account_private.is_account_approved()')
    ),
    (
      'public.submit_shift_report',
      (
        SELECT p.oid
        FROM pg_catalog.pg_proc AS p
        JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'submit_shift_report'
        ORDER BY p.oid
        LIMIT 1
      )
    )
),
function_metadata AS (
  SELECT
    rf.signature_text,
    rf.function_oid,
    pg_get_userbyid(p.proowner) AS owner_name,
    p.prosecdef AS security_definer,
    p.proconfig AS configuration,
    pg_get_functiondef(p.oid) AS definition
  FROM required_functions AS rf
  LEFT JOIN pg_catalog.pg_proc AS p ON p.oid = rf.function_oid
),
required_columns(table_name, column_name, expected_type) AS (
  VALUES
    ('products', 'id', 'uuid'),
    ('products', 'active', 'boolean'),
    ('inventory', 'product_id', 'uuid'),
    ('inventory', 'qty', 'integer'),
    ('inventory', 'avg_cost', 'numeric'),
    ('stock_movements', 'id', 'uuid'),
    ('stock_movements', 'product_id', 'uuid'),
    ('stock_movements', 'movement_type', 'text'),
    ('stock_movements', 'delta', 'integer'),
    ('stock_movements', 'qty_after', 'integer'),
    ('stock_movements', 'unit_cost', 'numeric'),
    ('stock_movements', 'avg_cost_after', 'numeric'),
    ('stock_movements', 'reference', 'text'),
    ('stock_movements', 'notes', 'text'),
    ('stock_movements', 'actor', 'uuid'),
    ('device_repairs', 'id', 'uuid'),
    ('device_repairs', 'product_id', 'uuid'),
    ('device_repairs', 'status', 'text'),
    ('device_repairs', 'repair_number', 'text'),
    ('customers', 'id', 'uuid'),
    ('projects', 'id', 'uuid'),
    ('profiles', 'id', 'uuid'),
    ('profiles', 'role', 'text')
),
column_metadata AS (
  SELECT
    rc.table_name,
    rc.column_name,
    rc.expected_type,
    c.data_type,
    c.udt_name,
    c.is_nullable,
    c.column_default
  FROM required_columns AS rc
  LEFT JOIN information_schema.columns AS c
    ON c.table_schema = 'public'
   AND c.table_name = rc.table_name
   AND c.column_name = rc.column_name
),
required_tables(table_name) AS (
  VALUES
    ('products'),
    ('inventory'),
    ('stock_movements'),
    ('device_repairs'),
    ('customers'),
    ('projects'),
    ('profiles'),
    ('shift_reports')
),
table_metadata AS (
  SELECT
    rt.table_name,
    CASE WHEN n.nspname = 'public' THEN c.oid END AS table_oid,
    CASE WHEN n.nspname = 'public' THEN c.relrowsecurity END AS relrowsecurity,
    CASE WHEN n.nspname = 'public' THEN c.relforcerowsecurity END AS relforcerowsecurity
  FROM required_tables AS rt
  LEFT JOIN pg_catalog.pg_class AS c
    ON c.relname = rt.table_name
  LEFT JOIN pg_catalog.pg_namespace AS n
    ON n.oid = c.relnamespace
),
policy_metadata AS (
  SELECT
    tm.table_name,
    p.polname AS policy_name,
    CASE p.polpermissive WHEN true THEN 'PERMISSIVE' ELSE 'RESTRICTIVE' END AS policy_mode,
    CASE p.polcmd
      WHEN 'r' THEN 'SELECT'
      WHEN 'a' THEN 'INSERT'
      WHEN 'w' THEN 'UPDATE'
      WHEN 'd' THEN 'DELETE'
      WHEN '*' THEN 'ALL'
      ELSE p.polcmd::text
    END AS command,
    pg_get_expr(p.polqual, p.polrelid) AS using_expression,
    pg_get_expr(p.polwithcheck, p.polrelid) AS check_expression
  FROM table_metadata AS tm
  LEFT JOIN pg_catalog.pg_policy AS p ON p.polrelid = tm.table_oid
),
constraint_metadata AS (
  SELECT
    n.nspname AS schema_name,
    c.relname AS table_name,
    con.conname AS constraint_name,
    CASE con.contype
      WHEN 'p' THEN 'PRIMARY KEY'
      WHEN 'f' THEN 'FOREIGN KEY'
      WHEN 'u' THEN 'UNIQUE'
      WHEN 'c' THEN 'CHECK'
      WHEN 'x' THEN 'EXCLUSION'
      ELSE con.contype::text
    END AS constraint_type,
    pg_get_constraintdef(con.oid, true) AS definition
  FROM pg_catalog.pg_constraint AS con
  JOIN pg_catalog.pg_class AS c ON c.oid = con.conrelid
  JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN (SELECT table_name FROM required_tables)
),
role_metadata AS (
  SELECT rolname
  FROM pg_catalog.pg_roles
  WHERE rolname IN ('anon', 'authenticated', 'service_role', 'postgres')
),
table_grants AS (
  SELECT
    tm.table_name,
    r.rolname AS role_name,
    has_table_privilege(r.rolname, tm.table_oid, 'SELECT') AS can_select,
    has_table_privilege(r.rolname, tm.table_oid, 'INSERT') AS can_insert,
    has_table_privilege(r.rolname, tm.table_oid, 'UPDATE') AS can_update,
    has_table_privilege(r.rolname, tm.table_oid, 'DELETE') AS can_delete,
    has_table_privilege(r.rolname, tm.table_oid, 'TRUNCATE') AS can_truncate
  FROM table_metadata AS tm
  CROSS JOIN role_metadata AS r
  WHERE tm.table_oid IS NOT NULL
),
function_grants AS (
  SELECT
    fm.signature_text,
    r.rolname AS role_name,
    has_function_privilege(r.rolname, fm.function_oid, 'EXECUTE') AS can_execute
  FROM function_metadata AS fm
  CROSS JOIN role_metadata AS r
  WHERE fm.function_oid IS NOT NULL
),
shift_dependencies AS (
  SELECT string_agg(pg_describe_object(d.classid, d.objid, d.objsubid), E'\n' ORDER BY d.objid) AS dependency_list
  FROM function_metadata AS fm
  JOIN pg_catalog.pg_depend AS d
    ON d.objid = fm.function_oid
  WHERE fm.signature_text = 'public.submit_shift_report'
),
migration_history AS (
  SELECT
    EXISTS (
      SELECT 1
      FROM pg_catalog.pg_namespace
      WHERE nspname = 'supabase_migrations'
    ) AS schema_exists,
    EXISTS (
      SELECT 1
      FROM pg_catalog.pg_namespace AS n
      JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
      WHERE n.nspname = 'supabase_migrations'
        AND c.relname = 'schema_migrations'
    ) AS relation_exists
),
results(check_id, category, status, item, observed) AS (
  SELECT
    'function.' || signature_text,
    'required function',
    CASE WHEN function_oid IS NULL THEN 'FAIL' ELSE 'PASS' END,
    signature_text,
    CASE
      WHEN function_oid IS NULL THEN 'Function is missing'
      ELSE 'Function exists'
    END
  FROM function_metadata

  UNION ALL

  SELECT
    'function.security.' || signature_text,
    'function security',
    CASE
      WHEN function_oid IS NULL THEN 'UNKNOWN'
      WHEN signature_text IN (
        'public.record_stock_movement(uuid,text,integer,numeric,text,text)'
      ) AND security_definer THEN 'PASS'
      WHEN signature_text = 'public.record_stock_movement(uuid,text,integer,numeric,text,text)'
        AND NOT security_definer THEN 'FAIL'
      WHEN signature_text = 'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
        AND NOT security_definer THEN 'PASS'
      WHEN signature_text = 'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
        AND security_definer THEN 'FAIL'
      WHEN signature_text IN (
        'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
        'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
      ) THEN 'UNKNOWN'
      WHEN signature_text = 'quote_studio_account_private.is_account_approved()'
        AND security_definer THEN 'UNKNOWN'
      ELSE 'PASS'
    END,
    signature_text,
    'owner=' || coalesce(owner_name, 'unknown')
      || '; security_definer=' || coalesce(security_definer::text, 'unknown')
      || '; config=' || coalesce(array_to_string(configuration, ', '), 'none')
  FROM function_metadata

  UNION ALL

  SELECT
    'function.definition.' || signature_text,
    'function definition',
    CASE WHEN definition IS NULL THEN 'UNKNOWN' ELSE 'PASS' END,
    signature_text,
    coalesce(definition, 'Definition unavailable')
  FROM function_metadata

  UNION ALL

  SELECT
    'column.' || table_name || '.' || column_name,
    'required column',
    CASE
      WHEN data_type IS NULL THEN 'FAIL'
      WHEN expected_type = 'numeric' AND data_type = 'numeric' THEN 'PASS'
      WHEN expected_type = 'text' AND data_type IN ('text', 'character varying') THEN 'PASS'
      WHEN data_type = expected_type THEN 'PASS'
      ELSE 'FAIL'
    END,
    table_name || '.' || column_name,
    'expected=' || expected_type
      || '; observed=' || coalesce(data_type || ' (' || udt_name || ')', 'missing')
      || '; nullable=' || coalesce(is_nullable, 'unknown')
      || '; default=' || coalesce(column_default, 'none')
  FROM column_metadata

  UNION ALL

  SELECT
    'constraint.' || table_name || '.' || constraint_name,
    'existing constraint',
    'PASS',
    table_name || '.' || constraint_name,
    constraint_type || ': ' || definition
  FROM constraint_metadata

  UNION ALL

  SELECT
    'rls.' || table_name,
    'RLS',
    CASE
      WHEN table_oid IS NULL THEN 'FAIL'
      WHEN relrowsecurity THEN 'PASS'
      ELSE 'FAIL'
    END,
    table_name,
    'enabled=' || coalesce(relrowsecurity::text, 'false')
      || '; forced=' || coalesce(relforcerowsecurity::text, 'false')
  FROM table_metadata

  UNION ALL

  SELECT
    'policy.' || table_name || '.' || coalesce(policy_name, 'none'),
    'RLS policy',
    CASE WHEN policy_name IS NULL THEN 'UNKNOWN' ELSE 'PASS' END,
    table_name || '.' || coalesce(policy_name, 'none'),
    coalesce(
      policy_mode || ' ' || command
        || '; using=' || coalesce(using_expression, 'none')
        || '; check=' || coalesce(check_expression, 'none'),
      'No policy metadata found'
    )
  FROM policy_metadata

  UNION ALL

  SELECT
    'grant.table.' || table_name || '.' || role_name,
    'effective table grants',
    CASE
      WHEN role_name IN ('anon', 'authenticated', 'service_role')
       AND (can_insert OR can_update OR can_delete OR can_truncate)
       AND table_name IN ('inventory', 'stock_movements')
        THEN 'UNKNOWN'
      ELSE 'PASS'
    END,
    table_name || ' as ' || role_name,
    'select=' || can_select::text
      || '; insert=' || can_insert::text
      || '; update=' || can_update::text
      || '; delete=' || can_delete::text
      || '; truncate=' || can_truncate::text
  FROM table_grants

  UNION ALL

  SELECT
    'grant.function.' || signature_text || '.' || role_name,
    'effective function grant',
    CASE WHEN can_execute THEN 'PASS' ELSE 'UNKNOWN' END,
    signature_text || ' as ' || role_name,
    'execute=' || can_execute::text
  FROM function_grants

  UNION ALL

  SELECT
    'authorization.account_approval',
    'account approval',
    CASE
      WHEN function_oid IS NULL THEN 'FAIL'
      WHEN security_definer THEN 'UNKNOWN'
      ELSE 'PASS'
    END,
    signature_text,
    'The migration calls this function before authorized inventory mutations; owner='
      || coalesce(owner_name, 'unknown')
      || '; security_definer=' || coalesce(security_definer::text, 'unknown')
  FROM function_metadata
  WHERE signature_text = 'quote_studio_account_private.is_account_approved()'

  UNION ALL

  SELECT
    'compatibility.shift_report',
    'shift-report compatibility',
    CASE
      WHEN function_oid IS NULL THEN 'UNKNOWN'
      WHEN definition ILIKE '%record_stock_movement%'
        OR coalesce(dependency_list, '') ILIKE '%record_stock_movement%'
        THEN 'PASS'
      ELSE 'UNKNOWN'
    END,
    'public.submit_shift_report',
    'definition=' || coalesce(definition, 'unavailable')
      || '; dependencies=' || coalesce(dependency_list, 'unavailable')
  FROM function_metadata
  CROSS JOIN shift_dependencies
  WHERE signature_text = 'public.submit_shift_report'

  UNION ALL

  SELECT
    'migration_history',
    'migration history',
    CASE WHEN relation_exists THEN 'UNKNOWN' ELSE 'UNKNOWN' END,
    'supabase_migrations.schema_migrations',
    CASE
      WHEN relation_exists THEN 'History relation exists, but row-level history was not queried'
      WHEN schema_exists THEN 'Schema exists but schema_migrations relation is not available'
      ELSE 'Migration history not available'
    END
  FROM migration_history
)
SELECT
  check_id,
  category,
  status,
  item,
  observed
FROM results
ORDER BY
  CASE status WHEN 'FAIL' THEN 1 WHEN 'UNKNOWN' THEN 2 ELSE 3 END,
  category,
  item;
