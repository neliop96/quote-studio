-- STAGING ONLY: bzejwackkozoqqrxfnrz. Review and approve before execution.
-- Caller-based workaround: PostgreSQL cannot remove existing argument defaults
-- with CREATE OR REPLACE. Both private overloads and their defaults remain
-- unchanged; the two known six-argument callers explicitly pass a seventh NULL.
-- The project reference cannot be verified from these database catalogs.
-- Body fingerprints are SHA-256 of UTF-8 prosrc with CRLF normalized to LF.
-- Helpers come from the Foundation migration; callers come from the secure
-- inventory migration with the account-approval guard inserted by its migration.
-- Unexpected definitions raise an error, aborting the transaction; the runner
-- must stop on error and roll back rather than continuing after failure.
BEGIN;
SET LOCAL search_path = pg_catalog, pg_temp;

DO $hotfix$
DECLARE
  six oid := to_regprocedure(
    'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
  );
  seven oid := to_regprocedure(
    'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)'
  );
  target record;
  helper record;
  helper_before record;
  helper_after record;
  six_definition text;
  seven_definition text;
  six_acl aclitem[];
  seven_acl aclitem[];
  before_routine record;
  after_routine record;
  old_pattern text;
  fixed_pattern text;
  definition text;
  updated_definition text;
  old_count integer;
  fixed_count integer;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run this hotfix as postgres' USING ERRCODE = '42501';
  END IF;
  IF six IS NULL OR seven IS NULL THEN
    RAISE EXCEPTION 'Both private record_stock_movement overloads are required';
  END IF;
  IF (SELECT count(*)
      FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'quote_studio_inventory_private'
        AND p.proname = 'record_stock_movement') <> 2 THEN
    RAISE EXCEPTION 'Unexpected private record_stock_movement overloads; inspect before proceeding';
  END IF;
  IF to_regrole('anon') IS NULL OR to_regrole('authenticated') IS NULL
     OR to_regrole('service_role') IS NULL THEN
    RAISE EXCEPTION 'Required Supabase roles are missing';
  END IF;

  FOR helper IN
    SELECT * FROM (VALUES
      (six, 3, ARRAY['p_product', 'p_type', 'p_quantity', 'p_cost',
                     'p_reference', 'p_notes'],
       '4a14b766e85ee4bd1404df25dd1c8f2e5eab4228ce53ed888b695e8971268192'),
      (seven, 4, ARRAY['p_product', 'p_type', 'p_quantity', 'p_cost',
                       'p_reference', 'p_notes', 'p_destination_id'],
       '91f1c14dd5b4307f48828608aa54826ad8747b5609c76583b0d01470aa3831bd')
    ) AS helpers(oid, default_count, argument_names, body_sha256)
  LOOP
    SELECT p.*, l.lanname INTO helper_before
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_language AS l ON l.oid = p.prolang
    WHERE p.oid = helper.oid;

    IF NOT FOUND
       OR helper_before.prokind <> 'f'
       OR helper_before.lanname <> 'plpgsql'
       OR helper_before.prorettype <> 'jsonb'::regtype
       OR helper_before.proretset OR helper_before.proisstrict
       OR helper_before.proleakproof OR helper_before.prosecdef
       OR helper_before.provariadic <> 0
       OR helper_before.provolatile <> 'v' OR helper_before.proparallel <> 'u'
       OR helper_before.proowner <> 'postgres'::regrole
       OR helper_before.pronargdefaults <> helper.default_count
       OR helper_before.proargnames IS DISTINCT FROM helper.argument_names
       OR helper_before.proconfig IS DISTINCT FROM ARRAY['search_path=""']::text[]
       OR pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
            replace(helper_before.prosrc, E'\r\n', E'\n'), 'UTF8'
          )), 'hex') IS DISTINCT FROM helper.body_sha256 THEN
      RAISE EXCEPTION 'Private helper definition differs from the reviewed Foundation: %',
        helper.oid::regprocedure;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM pg_catalog.aclexplode(
        coalesce(helper_before.proacl, pg_catalog.acldefault('f', helper_before.proowner))
      ) AS privilege
      WHERE privilege.grantee <> helper_before.proowner
    ) OR NOT pg_catalog.has_function_privilege('postgres', helper.oid, 'EXECUTE')
      OR pg_catalog.has_function_privilege('anon', helper.oid, 'EXECUTE')
      OR pg_catalog.has_function_privilege('authenticated', helper.oid, 'EXECUTE')
      OR pg_catalog.has_function_privilege('service_role', helper.oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'Private helper EXECUTE privileges differ from the reviewed restrictions: %',
        helper.oid::regprocedure;
    END IF;

    IF helper.oid = six THEN
      six_definition := pg_catalog.pg_get_functiondef(six);
      six_acl := helper_before.proacl;
    ELSE
      seven_definition := pg_catalog.pg_get_functiondef(seven);
      seven_acl := helper_before.proacl;
    END IF;
  END LOOP;

  FOR target IN
    SELECT * FROM (VALUES
      (
        'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
        '(quote_studio_inventory_private[.]record_stock_movement[[:space:]]*[(][[:space:]]*p_product[[:space:]]*,[[:space:]]*p_type[[:space:]]*,[[:space:]]*p_quantity[[:space:]]*,[[:space:]]*p_cost[[:space:]]*,[[:space:]]*p_reference[[:space:]]*,[[:space:]]*p_notes)',
        '([[:space:]]*[)])',
        3, ARRAY['p_product', 'p_type', 'p_quantity', 'p_cost', 'p_reference', 'p_notes'],
        'a223ec93b9a046b7e1ae59092cf1e07374631e2b69101bbde35ae074bec69da4',
        '18dc66cb2dad07bbdf7c2f9e6bb3f26536cf2546e312e91afd8375a05983f945'
      ),
      (
        'public.submit_shift_report(uuid)',
        '(quote_studio_inventory_private[.]record_stock_movement[[:space:]]*[(][[:space:]]*v_product_id[[:space:]]*,[[:space:]]*''issue''[[:space:]]*,[[:space:]]*v_quantity[[:space:]]*,[[:space:]]*null::numeric[[:space:]]*,[[:space:]]*left[(]''Shift report ''[[:space:]]*[|][|][[:space:]]*v_report[.]id::text[[:space:]]*,[[:space:]]*120[[:space:]]*[)][[:space:]]*,[[:space:]]*v_notes)',
        '([[:space:]]*[)])',
        0, ARRAY['p_report'],
        '0b7aa4aff1fcc4304ecd8600644e5c3fb2be98e58e641457571255009dc023d6',
        '1affe2e97ffb9c910bc6c74beb9d88b22fb6a56c2de156d5ead55ef3aa2cf843'
      )
    ) AS targets(signature, call_prefix, call_suffix, default_count, argument_names,
                 original_sha256, fixed_sha256)
  LOOP
    SELECT p.*, l.lanname
    INTO before_routine
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_language AS l ON l.oid = p.prolang
    WHERE p.oid = to_regprocedure(target.signature);

    IF NOT FOUND OR before_routine.proowner <> 'postgres'::regrole
       OR before_routine.prokind <> 'f' OR NOT before_routine.prosecdef
       OR before_routine.lanname <> 'plpgsql'
       OR before_routine.prorettype <> 'jsonb'::regtype
       OR before_routine.proretset OR before_routine.proisstrict
       OR before_routine.proleakproof OR before_routine.provolatile <> 'v'
       OR before_routine.proparallel <> 'u'
       OR before_routine.pronargdefaults <> target.default_count
       OR before_routine.proargnames IS DISTINCT FROM target.argument_names
       OR before_routine.proconfig IS DISTINCT FROM ARRAY['search_path=""']::text[]
       OR pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
            replace(before_routine.prosrc, E'\r\n', E'\n'), 'UTF8'
          )), 'hex') NOT IN (target.original_sha256, target.fixed_sha256) THEN
      RAISE EXCEPTION 'Missing or unexpected approved SECURITY DEFINER caller: %',
        target.signature;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM pg_catalog.aclexplode(
        coalesce(before_routine.proacl, pg_catalog.acldefault('f', before_routine.proowner))
      ) AS privilege
      WHERE privilege.grantee NOT IN (
        before_routine.proowner, 'authenticated'::regrole, 'service_role'::regrole
      ) OR (privilege.grantee <> before_routine.proowner AND privilege.is_grantable)
    ) OR pg_catalog.has_function_privilege('anon', before_routine.oid, 'EXECUTE')
      OR NOT pg_catalog.has_function_privilege('authenticated', before_routine.oid, 'EXECUTE')
      OR NOT pg_catalog.has_function_privilege('service_role', before_routine.oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'Unexpected caller EXECUTE privileges: %', target.signature;
    END IF;

    old_pattern := target.call_prefix || target.call_suffix;
    fixed_pattern := target.call_prefix
      || '[[:space:]]*,[[:space:]]*NULL::uuid' || target.call_suffix;
    old_count := regexp_count(before_routine.prosrc, old_pattern, 1, 'i');
    fixed_count := regexp_count(before_routine.prosrc, fixed_pattern, 1, 'i');
    IF NOT ((old_count = 1 AND fixed_count = 0)
            OR (old_count = 0 AND fixed_count = 1)) THEN
      RAISE EXCEPTION 'Unexpected private-helper call in %; inspect before proceeding',
        target.signature;
    END IF;

    definition := pg_catalog.pg_get_functiondef(before_routine.oid);
    IF old_count = 1 THEN
      IF regexp_count(definition, old_pattern, 1, 'i') <> 1 THEN
        RAISE EXCEPTION 'Cannot safely identify the call in %', target.signature;
      END IF;
      updated_definition := regexp_replace(
        definition, old_pattern, E'\\1, NULL::uuid\\2', 'i'
      );
      EXECUTE updated_definition;
    ELSE
      updated_definition := definition;
    END IF;

    SELECT p.proowner, p.proacl, p.prosrc INTO after_routine
    FROM pg_catalog.pg_proc AS p WHERE p.oid = before_routine.oid;
    IF NOT FOUND
       OR after_routine.proowner IS DISTINCT FROM before_routine.proowner
       OR after_routine.proacl IS DISTINCT FROM before_routine.proacl
       OR regexp_count(after_routine.prosrc, old_pattern, 1, 'i') <> 0
       OR regexp_count(after_routine.prosrc, fixed_pattern, 1, 'i') <> 1
       OR pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
            replace(after_routine.prosrc, E'\r\n', E'\n'), 'UTF8'
          )), 'hex') IS DISTINCT FROM target.fixed_sha256
       OR pg_catalog.pg_get_functiondef(before_routine.oid)
          IS DISTINCT FROM updated_definition THEN
      RAISE EXCEPTION 'Caller properties or body changed unexpectedly: %',
        target.signature;
    END IF;
  END LOOP;

  FOR helper IN
    SELECT * FROM (VALUES
      (six, six_definition, six_acl), (seven, seven_definition, seven_acl)
    ) AS helpers(oid, definition, privileges)
  LOOP
    SELECT p.proowner, p.proacl, pg_catalog.pg_get_functiondef(p.oid) AS definition
    INTO helper_after
    FROM pg_catalog.pg_proc AS p WHERE p.oid = helper.oid;
    IF NOT FOUND OR helper_after.proowner <> 'postgres'::regrole
       OR helper_after.proacl IS DISTINCT FROM helper.privileges
       OR helper_after.definition IS DISTINCT FROM helper.definition THEN
      RAISE EXCEPTION 'Private helper changed during hotfix: %',
        helper.oid::regprocedure;
    END IF;
  END LOOP;
END;
$hotfix$;

COMMIT;

-- Read-only review: both defaults remain by design, so the overload ambiguity
-- itself is NOT eliminated. Review every listed caller, including any not
-- represented in the local migrations, before approving this workaround.
SELECT p.oid::regprocedure AS signature, p.pronargdefaults,
       pg_catalog.pg_get_userbyid(p.proowner) AS owner,
       p.prosecdef AS security_definer, p.provolatile, p.proparallel,
       p.proconfig, p.proacl
FROM pg_catalog.pg_proc AS p
WHERE p.oid IN (
  to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'),
  to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)'),
  to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)'),
  to_regprocedure('public.submit_shift_report(uuid)')
)
ORDER BY p.oid::regprocedure::text;

SELECT p.oid::regprocedure AS caller,
       pg_catalog.pg_get_functiondef(p.oid) AS definition
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
WHERE p.prokind = 'f'
  AND (n.nspname = 'public' OR n.nspname LIKE 'quote_studio\_%' ESCAPE '\')
  AND p.prosrc ~* 'quote_studio_inventory_private[.]record_stock_movement[[:space:]]*[(]'
ORDER BY p.oid::regprocedure::text;

-- Candidate positional default-argument overlaps in application schemas.
-- This does not cover named calls, implicit casts, domains, variadics, dynamic
-- SQL, extensions outside these schemas, or callers in external applications.
SELECT n.nspname, a.proname, a.oid::regprocedure AS first_overload,
       b.oid::regprocedure AS second_overload, arity.n AS supplied_arguments
FROM pg_catalog.pg_proc AS a
JOIN pg_catalog.pg_proc AS b
  ON b.pronamespace = a.pronamespace AND b.proname = a.proname AND b.oid > a.oid
JOIN pg_catalog.pg_namespace AS n ON n.oid = a.pronamespace
CROSS JOIN LATERAL generate_series(
  greatest(a.pronargs - a.pronargdefaults, b.pronargs - b.pronargdefaults)::integer,
  least(a.pronargs, b.pronargs)::integer
) AS arity(n)
WHERE a.prokind = 'f' AND b.prokind = 'f'
  AND a.provariadic = 0 AND b.provariadic = 0
  AND (a.pronargdefaults > 0 OR b.pronargdefaults > 0)
  AND (n.nspname = 'public' OR n.nspname LIKE 'quote_studio\_%' ESCAPE '\')
  AND NOT EXISTS (
    SELECT 1 FROM generate_series(0, arity.n - 1) AS i(n)
    WHERE a.proargtypes[i.n] <> b.proargtypes[i.n]
  )
ORDER BY n.nspname, a.proname, a.oid::regprocedure::text,
         b.oid::regprocedure::text, arity.n;
