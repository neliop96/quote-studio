-- Quote Studio Inventory 2.0: read-only post-migration validation.
-- Target: bzejwackkozoqqrxfnrz (STAGING only).
-- Returns one PASS/FAIL/UNKNOWN result set and performs no writes.

WITH
required_tables(table_name) AS (
  VALUES
    ('inventory_condition_balances'),
    ('inventory_condition_movements'),
    ('inventory_repair_returns'),
    ('inventory_units'),
    ('inventory_installations'),
    ('inventory_issue_destinations')
),
required_functions(signature_text) AS (
  VALUES
    ('public.record_condition_stock_movement(uuid,text,text,integer,numeric,text,text,text)'),
    ('public.record_condition_stock_issue(uuid,text,integer,text,text,text,uuid,uuid,text,text,text)'),
    ('public.transfer_condition_stock(uuid,text,text,integer,text,text)'),
    ('public.record_serialized_condition_receipt(uuid,text,text,numeric,text,text)'),
    ('public.record_serialized_condition_issue(uuid,text,text,text,uuid,uuid,text,text,text)'),
    ('public.receive_repair_inventory(uuid)'),
    ('public.set_repair_inventory_inspection(uuid,text,text)')
),
checks(check_id, category, status, observed) AS (
  SELECT
    'table.' || rt.table_name,
    'object existence',
    CASE WHEN to_regclass('public.' || rt.table_name) IS NULL THEN 'FAIL' ELSE 'PASS' END,
    coalesce(to_regclass('public.' || rt.table_name)::text, 'missing')
  FROM required_tables AS rt

  UNION ALL

  SELECT
    'function.' || rf.signature_text,
    'function existence',
    CASE WHEN to_regprocedure(rf.signature_text) IS NULL THEN 'FAIL' ELSE 'PASS' END,
    coalesce(to_regprocedure(rf.signature_text)::text, 'missing')
  FROM required_functions AS rf

  UNION ALL

  SELECT
    'rls.' || c.relname,
    'RLS',
    CASE WHEN c.relrowsecurity THEN 'PASS' ELSE 'FAIL' END,
    'enabled=' || c.relrowsecurity::text || '; forced=' || c.relforcerowsecurity::text
  FROM pg_catalog.pg_class AS c
  JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN (SELECT table_name FROM required_tables)

  UNION ALL

  SELECT
    'grant.' || c.relname || '.' || r.rolname,
    'table privileges',
    CASE
      WHEN r.rolname IN ('anon', 'authenticated', 'service_role')
       AND (has_table_privilege(r.rolname, c.oid, 'INSERT')
         OR has_table_privilege(r.rolname, c.oid, 'UPDATE')
         OR has_table_privilege(r.rolname, c.oid, 'DELETE')
         OR has_table_privilege(r.rolname, c.oid, 'TRUNCATE'))
        THEN 'FAIL'
      ELSE 'PASS'
    END,
    'select=' || has_table_privilege(r.rolname, c.oid, 'SELECT')::text
      || '; insert=' || has_table_privilege(r.rolname, c.oid, 'INSERT')::text
      || '; update=' || has_table_privilege(r.rolname, c.oid, 'UPDATE')::text
      || '; delete=' || has_table_privilege(r.rolname, c.oid, 'DELETE')::text
      || '; truncate=' || has_table_privilege(r.rolname, c.oid, 'TRUNCATE')::text
  FROM pg_catalog.pg_class AS c
  JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
  CROSS JOIN pg_catalog.pg_roles AS r
  WHERE n.nspname = 'public'
    AND c.relname IN (SELECT table_name FROM required_tables)
    AND r.rolname IN ('anon', 'authenticated', 'service_role', 'postgres')

  UNION ALL

  SELECT
    'legacy.inventory',
    'legacy data preservation',
    'UNKNOWN',
    'Provide the pre-migration inventory count/quantity snapshot to compare; current rows='
      || count(*)::text || ', qty=' || coalesce(sum(qty), 0)::text
  FROM public.inventory

  UNION ALL

  SELECT
    'legacy.stock_movements',
    'legacy data preservation',
    'UNKNOWN',
    'Provide the pre-migration movement count snapshot to compare; current rows='
      || count(*)::text
  FROM public.stock_movements

  UNION ALL

  SELECT
    'legacy.shift_report_function',
    'shift-report compatibility',
    CASE
      WHEN to_regprocedure('public.submit_shift_report(uuid)') IS NULL THEN 'FAIL'
      WHEN pg_get_functiondef(
        to_regprocedure('public.submit_shift_report(uuid)')
      ) ILIKE '%record_stock_movement%' THEN 'PASS'
      ELSE 'UNKNOWN'
    END,
    coalesce(pg_get_functiondef(to_regprocedure('public.submit_shift_report(uuid)')),
      'function missing')

  UNION ALL

  SELECT
    'migration_history',
    'migration history',
    'UNKNOWN',
    CASE
      WHEN to_regclass('supabase_migrations.schema_migrations') IS NULL
        THEN 'Migration history relation is not available'
      ELSE 'Relation exists; verify applied versions separately'
    END
)
SELECT check_id, category, status, observed
FROM checks
ORDER BY CASE status WHEN 'FAIL' THEN 1 WHEN 'UNKNOWN' THEN 2 ELSE 3 END, check_id;
