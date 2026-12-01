-- REVIEW-ONLY PROPOSAL, NOT AN AUTOMATIC MIGRATION.
-- Intended for STAGING bzejwackkozoqqrxfnrz after separate approval and backup.
-- Database catalogs cannot establish the Supabase project reference: verify it
-- independently. Quiesce inventory traffic and review all callers first.
--
-- This only removes application-role access to deferred RPCs. It does NOT
-- prevent generic movement RPCs from modifying inspection-hold or serialized
-- stock, enforce product tracking modes, repair existing data, or resolve the
-- private-helper overload ambiguity. Those remain release blockers.
-- Existing pending returns must be resolved before restricting inspection.
-- Run with stop-on-error and roll back the transaction on any error.
BEGIN;

DO $proposal$
DECLARE
  signature text;
  routine oid;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run as postgres';
  END IF;
  IF pg_catalog.to_regrole('anon') IS NULL
     OR pg_catalog.to_regrole('authenticated') IS NULL
     OR pg_catalog.to_regrole('service_role') IS NULL
     OR pg_catalog.to_regclass('public.inventory_repair_returns') IS NULL THEN
    RAISE EXCEPTION 'Foundation prerequisites are missing';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.inventory_repair_returns WHERE inspection_status = 'pending'
  ) THEN
    RAISE EXCEPTION 'Pending repair returns must be resolved before disabling inspection';
  END IF;

  FOREACH signature IN ARRAY ARRAY[
    'public.record_serialized_condition_receipt(uuid,text,text,numeric,text,text)',
    'public.record_serialized_condition_issue(uuid,text,text,text,uuid,uuid,text,text,text)',
    'public.transfer_condition_stock(uuid,text,text,integer,text,text)',
    'public.receive_repair_inventory(uuid)',
    'public.set_repair_inventory_inspection(uuid,text,text)'
  ] LOOP
    routine := pg_catalog.to_regprocedure(signature);
    IF routine IS NULL OR NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_proc AS p
      WHERE p.oid = routine AND p.prokind = 'f'
        AND p.proowner = 'postgres'::pg_catalog.regrole AND p.prosecdef
        AND p.proconfig = ARRAY['search_path=""']::text[]
    ) THEN
      RAISE EXCEPTION 'Missing or unexpected deferred function: %', signature;
    END IF;
    IF EXISTS (
      SELECT 1 FROM pg_catalog.pg_proc AS p,
        LATERAL pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) AS privilege
      WHERE p.oid = routine AND privilege.grantee NOT IN (
        0, 'postgres'::pg_catalog.regrole, 'anon'::pg_catalog.regrole,
        'authenticated'::pg_catalog.regrole, 'service_role'::pg_catalog.regrole
      )
    ) THEN
      RAISE EXCEPTION 'Unexpected function grant; inspect before proceeding: %', signature;
    END IF;

    EXECUTE pg_catalog.format(
      'REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role',
      routine::pg_catalog.regprocedure
    );
    IF pg_catalog.has_function_privilege('anon', routine, 'EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated', routine, 'EXECUTE')
       OR pg_catalog.has_function_privilege('service_role', routine, 'EXECUTE') THEN
      RAISE EXCEPTION 'Effective EXECUTE remains through a role membership: %', signature;
    END IF;
  END LOOP;
END;
$proposal$;

COMMIT;
