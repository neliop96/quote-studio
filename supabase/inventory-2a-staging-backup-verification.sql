-- Quote Studio Inventory 2.0: read-only STAGING backup verification.
-- Target: bzejwackkozoqqrxfnrz (STAGING only).
-- Run in the STAGING SQL Editor before and after deployment.
-- This script returns one result set and performs no writes or function calls.

WITH
required_tables(table_name) AS (
  VALUES
    ('products'),
    ('inventory'),
    ('stock_movements'),
    ('device_repairs'),
    ('profiles'),
    ('customers'),
    ('projects'),
    ('shift_reports')
),
table_catalog AS (
  SELECT
    rt.table_name,
    c.oid AS table_oid,
    c.reltuples::bigint AS estimated_rows,
    c.relkind,
    c.relrowsecurity AS rls_enabled
  FROM required_tables AS rt
  LEFT JOIN pg_catalog.pg_class AS c ON c.relname = rt.table_name
  LEFT JOIN pg_catalog.pg_namespace AS n
    ON n.oid = c.relnamespace
   AND n.nspname = 'public'
  WHERE c.oid IS NULL OR n.nspname = 'public'
),
function_catalog AS (
  SELECT
    n.nspname || '.' || p.proname || '('
      || pg_get_function_identity_arguments(p.oid) || ')' AS signature,
    p.oid,
    pg_get_userbyid(p.proowner) AS owner_name,
    p.prosecdef AS security_definer
  FROM pg_catalog.pg_proc AS p
  JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
  WHERE n.nspname IN (
    'public',
    'quote_studio_inventory_private',
    'quote_studio_account_private'
  )
),
results(section, item, status, details) AS (
  SELECT
    'table',
    table_name,
    CASE WHEN table_oid IS NULL THEN 'FAIL' ELSE 'PASS' END,
    'estimated_rows=' || coalesce(estimated_rows::text, 'unknown')
      || '; relkind=' || coalesce(relkind::text, 'missing')
      || '; rls=' || coalesce(rls_enabled::text, 'unknown')
  FROM table_catalog

  UNION ALL

  SELECT
    'exact_count',
    'products',
    'PASS',
    'rows=' || count(*)::text
  FROM public.products

  UNION ALL

  SELECT
    'exact_count',
    'inventory',
    'PASS',
    'rows=' || count(*)::text
      || '; qty=' || coalesce(sum(qty), 0)::text
  FROM public.inventory

  UNION ALL

  SELECT
    'exact_count',
    'stock_movements',
    'PASS',
    'rows=' || count(*)::text
      || '; delta=' || coalesce(sum(delta), 0)::text
  FROM public.stock_movements

  UNION ALL

  SELECT
    'exact_count',
    'device_repairs',
    'PASS',
    'rows=' || count(*)::text
  FROM public.device_repairs

  UNION ALL

  SELECT
    'exact_count',
    'profiles',
    'PASS',
    'rows=' || count(*)::text
  FROM public.profiles

  UNION ALL

  SELECT
    'exact_count',
    'customers',
    'PASS',
    'rows=' || count(*)::text
  FROM public.customers

  UNION ALL

  SELECT
    'exact_count',
    'projects',
    'PASS',
    'rows=' || count(*)::text
  FROM public.projects

  UNION ALL

  SELECT
    'exact_count',
    'shift_reports',
    'PASS',
    'rows=' || count(*)::text
  FROM public.shift_reports

  UNION ALL

  SELECT
    'function',
    signature,
    'PASS',
    'owner=' || owner_name || '; security_definer=' || security_definer::text
      || E'\n' || pg_get_functiondef(oid)
  FROM function_catalog

  UNION ALL

  SELECT
    'sequence',
    sequencename,
    'PASS',
    'owner=' || sequenceowner
      || '; last_value=' || coalesce(last_value::text, 'NULL')
      || '; increment=' || increment_by::text
  FROM pg_catalog.pg_sequences
  WHERE schemaname = 'public'
    AND sequencename = 'device_repairs_repair_number_seq'

  UNION ALL

  SELECT
    'migration_history',
    'supabase_migrations.schema_migrations',
    CASE
      WHEN NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_namespace
        WHERE nspname = 'supabase_migrations'
      ) THEN 'NOT_AVAILABLE'
      WHEN NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_namespace AS n
        JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
        WHERE n.nspname = 'supabase_migrations'
          AND c.relname = 'schema_migrations'
      ) THEN 'NOT_AVAILABLE'
      WHEN NOT has_schema_privilege(
        current_user,
        (
          SELECT oid
          FROM pg_catalog.pg_namespace
          WHERE nspname = 'supabase_migrations'
        ),
        'USAGE'
      ) THEN 'INACCESSIBLE'
      WHEN NOT has_table_privilege(
        current_user,
        (
          SELECT c.oid
          FROM pg_catalog.pg_namespace AS n
          JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
          WHERE n.nspname = 'supabase_migrations'
            AND c.relname = 'schema_migrations'
        ),
        'SELECT'
      ) THEN 'INACCESSIBLE'
      ELSE 'AVAILABLE'
    END,
    CASE
      WHEN NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_namespace
        WHERE nspname = 'supabase_migrations'
      ) THEN 'schema is absent'
      WHEN NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_namespace AS n
        JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
        WHERE n.nspname = 'supabase_migrations'
          AND c.relname = 'schema_migrations'
      ) THEN 'schema exists but relation is absent'
      WHEN NOT has_schema_privilege(
        current_user,
        (
          SELECT oid
          FROM pg_catalog.pg_namespace
          WHERE nspname = 'supabase_migrations'
        ),
        'USAGE'
      ) THEN 'schema exists but current_user lacks USAGE'
      WHEN NOT has_table_privilege(
        current_user,
        (
          SELECT c.oid
          FROM pg_catalog.pg_namespace AS n
          JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid
          WHERE n.nspname = 'supabase_migrations'
            AND c.relname = 'schema_migrations'
        ),
        'SELECT'
      ) THEN 'relation exists but current_user lacks SELECT'
      ELSE 'relation is visible and readable; inspect columns before querying rows'
    END
)
SELECT section, item, status, details
FROM results
ORDER BY section, item;
