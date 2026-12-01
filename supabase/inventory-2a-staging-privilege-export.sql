-- Quote Studio Inventory 2.0: read-only STAGING owner/grant export.
-- Target: bzejwackkozoqqrxfnrz (STAGING only).
-- Run in the STAGING SQL Editor as a privileged administrator.
-- This returns one result set and performs no writes or function calls.

WITH object_metadata AS (
  SELECT
    'schema' AS object_type,
    n.nspname AS object_identity,
    pg_get_userbyid(n.nspowner) AS owner_name,
    n.nspacl::text AS acl,
    NULL::boolean AS security_definer,
    NULL::text[] AS configuration
  FROM pg_catalog.pg_namespace AS n
  WHERE n.nspname IN (
    'public',
    'quote_studio_inventory_private',
    'quote_studio_account_private'
  )

  UNION ALL

  SELECT
    CASE c.relkind
      WHEN 'S' THEN 'sequence'
      WHEN 'v' THEN 'view'
      WHEN 'm' THEN 'materialized view'
      ELSE 'table'
    END,
    n.nspname || '.' || c.relname,
    pg_get_userbyid(c.relowner),
    c.relacl::text,
    NULL::boolean,
    NULL::text[]
  FROM pg_catalog.pg_class AS c
  JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
  WHERE n.nspname IN (
    'public',
    'quote_studio_inventory_private',
    'quote_studio_account_private'
  )
    AND c.relkind IN ('r', 'S', 'v', 'm', 'p')

  UNION ALL

  SELECT
    'function',
    n.nspname || '.' || p.proname || '('
      || pg_get_function_identity_arguments(p.oid) || ')',
    pg_get_userbyid(p.proowner),
    p.proacl::text,
    p.prosecdef,
    p.proconfig
  FROM pg_catalog.pg_proc AS p
  JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
  WHERE n.nspname IN (
    'public',
    'quote_studio_inventory_private',
    'quote_studio_account_private'
  )
),
default_privileges AS (
  SELECT
    'default_privilege' AS object_type,
    n.nspname || ':' || r.rolname || ':' || d.defaclobjtype::text AS object_identity,
    pg_get_userbyid(d.defaclrole) AS owner_name,
    d.defaclacl::text AS acl,
    NULL::boolean AS security_definer,
    NULL::text[] AS configuration
  FROM pg_catalog.pg_default_acl AS d
  LEFT JOIN pg_catalog.pg_namespace AS n ON n.oid = d.defaclnamespace
  JOIN pg_catalog.pg_roles AS r ON r.oid = d.defaclrole
  WHERE n.nspname IS NULL
     OR n.nspname IN (
       'public',
       'quote_studio_inventory_private',
       'quote_studio_account_private'
     )
),
results AS (
  SELECT * FROM object_metadata
  UNION ALL
  SELECT * FROM default_privileges
)
SELECT
  object_type,
  object_identity,
  owner_name,
  acl,
  security_definer,
  configuration
FROM results
ORDER BY object_type, object_identity;
