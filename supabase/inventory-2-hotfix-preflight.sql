-- Read-only Inventory 2.0 hotfix inspection.
-- Target: bzejwackkozoqqrxfnrz (STAGING only); verify the project separately.
-- Fingerprints match the hotfix: SHA-256 of UTF-8 prosrc after CRLF-to-LF
-- normalization. For callers, both the original and fixed bodies are valid
-- preflight matches; body_state distinguishes them. MATCH checks the body only,
-- not the other security properties or every hotfix preflight condition.
-- Direct EXECUTE grants include PUBLIC and grant options; effective privileges
-- include inherited and PUBLIC privileges for the named roles.

WITH expected_functions(signature, expected_original_sha256, expected_fixed_sha256) AS (
  VALUES
    (
      'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)',
      '4a14b766e85ee4bd1404df25dd1c8f2e5eab4228ce53ed888b695e8971268192',
      NULL::text
    ),
    (
      'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)',
      '91f1c14dd5b4307f48828608aa54826ad8747b5609c76583b0d01470aa3831bd',
      NULL::text
    ),
    (
      'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
      'a223ec93b9a046b7e1ae59092cf1e07374631e2b69101bbde35ae074bec69da4',
      '18dc66cb2dad07bbdf7c2f9e6bb3f26536cf2546e312e91afd8375a05983f945'
    ),
    (
      'public.submit_shift_report(uuid)',
      '0b7aa4aff1fcc4304ecd8600644e5c3fb2be98e58e641457571255009dc023d6',
      '1affe2e97ffb9c910bc6c74beb9d88b22fb6a56c2de156d5ead55ef3aa2cf843'
    )
),
function_metadata AS (
  SELECT e.*, p.oid AS function_oid, p.proowner, p.prosecdef, p.proconfig,
         p.proacl,
         pg_catalog.encode(
           pg_catalog.sha256(pg_catalog.convert_to(
             pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8'
           )), 'hex'
         ) AS actual_sha256
  FROM expected_functions AS e
  LEFT JOIN pg_catalog.pg_proc AS p
    ON p.oid = pg_catalog.to_regprocedure(e.signature)
)
SELECT f.signature,
       f.actual_sha256,
       f.expected_original_sha256,
       f.expected_fixed_sha256,
       CASE
         WHEN f.actual_sha256 = f.expected_original_sha256
           OR f.actual_sha256 = f.expected_fixed_sha256 THEN 'MATCH'
         ELSE 'MISMATCH'
       END AS fingerprint_status,
       CASE
         WHEN f.function_oid IS NULL THEN 'MISSING'
         WHEN f.actual_sha256 = f.expected_fixed_sha256 THEN 'FIXED'
         WHEN f.actual_sha256 = f.expected_original_sha256
           AND f.expected_fixed_sha256 IS NOT NULL THEN 'ORIGINAL'
         WHEN f.actual_sha256 = f.expected_original_sha256 THEN 'UNCHANGED'
         ELSE 'UNRECOGNIZED'
       END AS body_state,
       pg_catalog.pg_get_userbyid(f.proowner) AS owner,
       CASE WHEN f.function_oid IS NULL THEN NULL
            WHEN f.prosecdef THEN 'SECURITY DEFINER'
            ELSE 'SECURITY INVOKER' END AS security_mode,
       ARRAY(
         SELECT setting
         FROM pg_catalog.unnest(f.proconfig) AS settings(setting)
         WHERE setting LIKE 'search_path=%'
       ) AS search_path_settings,
       f.proconfig AS all_function_settings,
       CASE WHEN f.function_oid IS NULL THEN NULL ELSE (
         SELECT coalesce(
           pg_catalog.jsonb_agg(
             pg_catalog.jsonb_build_object(
               'grantee', CASE WHEN acl.grantee = 0 THEN 'PUBLIC'
                               ELSE pg_catalog.pg_get_userbyid(acl.grantee) END,
               'grantor', pg_catalog.pg_get_userbyid(acl.grantor),
               'grantable', acl.is_grantable
             ) ORDER BY acl.grantee, acl.grantor
           ),
           '[]'::jsonb
         )
         FROM pg_catalog.aclexplode(
           coalesce(f.proacl, pg_catalog.acldefault('f', f.proowner))
         ) AS acl
         WHERE acl.privilege_type = 'EXECUTE'
       ) END AS direct_execute_grants,
       CASE WHEN f.function_oid IS NULL THEN NULL ELSE (
         SELECT pg_catalog.jsonb_object_agg(
           roles.role_name,
           CASE WHEN roles.role_oid IS NULL THEN NULL
                ELSE pg_catalog.has_function_privilege(
                  roles.role_oid, f.function_oid, 'EXECUTE'
                ) END
         )
         FROM (
           SELECT role_name, pg_catalog.to_regrole(role_name) AS role_oid
           FROM (VALUES ('postgres'), ('anon'), ('authenticated'), ('service_role'))
             AS names(role_name)
         ) AS roles
       ) END AS effective_execute
FROM function_metadata AS f
ORDER BY f.signature;
