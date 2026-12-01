-- LIVE Inventory 2.0 atomic deployment package.
-- Target: LIVE fssyblwhkqfarpbjujsb; independently verify the dashboard project.
-- Requires explicit production approval, verified backup, and the prerequisite
-- checks in LIVE_DEPLOYMENT_PLAN.md. Not a migration-history replay script.
-- Run this entire file as one batch as postgres, with application inventory and
-- shift-report writes quiesced. Do not execute component files separately.
-- No inner BEGIN/COMMIT remains: any error aborts this one transaction and the
-- final COMMIT rolls back if the transaction is in failed state. Stop on the
-- first error and explicitly issue ROLLBACK before any retry.
-- Excludes the LIVE repair prerequisites. Apply reviewed
-- 08_repair_tracking_phase1.sql and 09_repair_tracking_product_selection.sql
-- separately before this atomic package; the STAGING repair migrations are
-- not deployable to LIVE.
BEGIN;
SET LOCAL search_path = pg_catalog, pg_temp;
SET LOCAL quote_studio.inventory2_atomic_deploy = 'on';

-- >>> BEGIN COMPONENT: LIVE compatibility bridge (supabase/live-release/06_inventory_2_function_compatibility.sql) >>>
-- LIVE-specific Inventory 2.0 compatibility bridge.
-- Source snapshot: LIVE_function_inspection.txt (2026-11-20).
-- This file is a component of 07_inventory_2_atomic_deploy.sql, not a
-- separately executable deployment step. Do not execute it by itself.
-- The wrapper functions here call the six-argument helper; Foundation replaces
-- that helper and adds the seven-argument overload, then the unchanged caller
-- hotfix patches both callers to pass explicit NULL::uuid before commit.

LOCK TABLE public.products, public.inventory, public.stock_movements,
  public.shift_reports IN SHARE ROW EXCLUSIVE MODE;

DO $preflight$
DECLARE
  routine record;
  namespace_oid oid;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run the LIVE compatibility deployment as postgres'
      USING ERRCODE = '42501';
  end if;
  IF current_setting('quote_studio.inventory2_atomic_deploy', true)
       IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Run only through the reviewed atomic Inventory 2.0 deployment artifact';
  END IF;
  IF current_setting('server_version_num')::integer < 170000 THEN
    RAISE EXCEPTION 'PostgreSQL 17 or newer is required';
  END IF;

  IF to_regrole('anon') IS NULL OR to_regrole('authenticated') IS NULL
     OR to_regrole('service_role') IS NULL THEN
    RAISE EXCEPTION 'Expected Supabase database roles are missing';
  END IF;
  IF to_regprocedure('quote_studio_account_private.is_account_approved()') IS NULL
     OR to_regprocedure('quote_studio_account_private.require_account_approved()') IS NULL THEN
    RAISE EXCEPTION 'LIVE account-approval functions are missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = to_regprocedure('quote_studio_account_private.is_account_approved()')
      AND p.proowner = 'postgres'::regrole AND p.prokind = 'f'
      AND p.prosecdef AND p.provolatile = 's'
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = 'ea4a9f4a8f81662985e631c299be2efcfcb9d64fddee594806b8b0331b82afb3'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = to_regprocedure('quote_studio_account_private.require_account_approved()')
      AND p.proowner = 'postgres'::regrole AND p.prokind = 'f'
      AND p.prosecdef AND p.provolatile = 's'
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = '10b3dd81b1614c874584b02c9d9f61a887742062b58cdba120d7bb8cba8a9a33'
  ) THEN
    RAISE EXCEPTION 'LIVE account-approval definitions differ from the inspected snapshot';
  END IF;

  IF to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)') IS NULL
     OR to_regprocedure('public.submit_shift_report(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Inspected LIVE public functions are missing';
  END IF;
  IF (SELECT count(*) FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'record_stock_movement') <> 1
     OR (SELECT count(*) FROM pg_catalog.pg_proc p
         JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'submit_shift_report') <> 1 THEN
    RAISE EXCEPTION 'Unexpected public inventory or shift-report overloads';
  END IF;

  FOR routine IN
    SELECT * FROM (VALUES
      ('public.record_stock_movement(uuid,text,integer,numeric,text,text)',
       'b1305be6addcf3cf47239c58d36dfcf75b16f261eb241892404b17a699f58c7a',
       ARRAY['p_product','p_type','p_quantity','p_cost','p_reference','p_notes']::text[], 3),
      ('public.submit_shift_report(uuid)',
       '128fd2d55c393fa7ff3f1673830d84b1e95b9aa78845679c35956cd37488389e',
       ARRAY['p_report']::text[], 0)
    ) AS expected(signature, source_hash, argument_names, default_count)
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_language l ON l.oid = p.prolang
      WHERE p.oid = to_regprocedure(routine.signature)
        AND p.proowner = 'postgres'::regrole
        AND p.prokind = 'f' AND l.lanname = 'plpgsql'
        AND p.prosecdef AND p.provolatile = 'v' AND p.proparallel = 'u'
        AND p.prorettype = 'jsonb'::regtype
        AND NOT p.proretset AND NOT p.proisstrict AND NOT p.proleakproof
        AND p.provariadic = 0 AND p.pronargdefaults = routine.default_count
        AND p.proargnames IS NOT DISTINCT FROM routine.argument_names
        AND p.proconfig = ARRAY['search_path=""']::text[]
        AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
          pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
          = routine.source_hash
        AND NOT EXISTS (
          SELECT 1 FROM pg_catalog.aclexplode(
            coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
          ) a
          WHERE a.grantee NOT IN (
            p.proowner, 'authenticated'::regrole, 'service_role'::regrole
          ) OR a.privilege_type <> 'EXECUTE' OR a.is_grantable
        )
        AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
        AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
    ) THEN
      RAISE EXCEPTION 'LIVE source function or privileges differ from inspected snapshot: %',
        routine.signature;
    END IF;
  END LOOP;

  namespace_oid := pg_catalog.to_regnamespace('quote_studio_inventory_private');
  IF namespace_oid IS NOT NULL THEN
    IF EXISTS (
      SELECT 1 FROM pg_catalog.pg_namespace n
      WHERE n.oid = namespace_oid AND n.nspowner <> 'postgres'::regrole
    ) OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_class c WHERE c.relnamespace = namespace_oid
    ) OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_proc p WHERE p.pronamespace = namespace_oid
    ) OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_type t
      WHERE t.typnamespace = namespace_oid AND t.typrelid = 0
        AND t.typname NOT LIKE 'pg_%'
    ) THEN
      RAISE EXCEPTION 'Private inventory schema exists with unreviewed ownership or objects';
    END IF;
    IF pg_catalog.has_schema_privilege('anon', namespace_oid, 'USAGE')
       OR pg_catalog.has_schema_privilege('authenticated', namespace_oid, 'USAGE')
       OR pg_catalog.has_schema_privilege('service_role', namespace_oid, 'USAGE')
       OR pg_catalog.has_schema_privilege('anon', namespace_oid, 'CREATE')
       OR pg_catalog.has_schema_privilege('authenticated', namespace_oid, 'CREATE')
       OR pg_catalog.has_schema_privilege('service_role', namespace_oid, 'CREATE') THEN
      RAISE EXCEPTION 'Private inventory schema grants differ from reviewed restrictions';
    END IF;
    IF EXISTS (
      SELECT 1 FROM pg_catalog.aclexplode(
        coalesce((SELECT n.nspacl FROM pg_catalog.pg_namespace n WHERE n.oid = namespace_oid),
                 pg_catalog.acldefault('n', 'postgres'::regrole))
      ) a
      WHERE a.grantee NOT IN ('postgres'::regrole)
         OR a.privilege_type <> 'USAGE' AND a.privilege_type <> 'CREATE'
    ) THEN
      RAISE EXCEPTION 'Private inventory schema has an unexpected direct grant';
    END IF;
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
      AND p.prosrc ~* 'quote_studio_inventory_private[[:space:]]*[.][[:space:]]*(record_stock_movement|apply_condition_movement)[[:space:]]*[(]'
  ) THEN
    RAISE EXCEPTION 'Existing stored callers of private inventory helpers require review';
  END IF;
END;
$preflight$;

CREATE SCHEMA IF NOT EXISTS quote_studio_inventory_private AUTHORIZATION postgres;
REVOKE ALL ON SCHEMA quote_studio_inventory_private
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION quote_studio_inventory_private.record_stock_movement(
  p_product uuid, p_type text, p_quantity integer,
  p_cost numeric DEFAULT NULL, p_reference text DEFAULT '', p_notes text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_stock public.inventory%rowtype;
  v_delta integer;
  v_qty integer;
  v_avg numeric(14,4);
  v_cost numeric(14,4);
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Login required'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = p_product AND active = true) THEN
    RAISE EXCEPTION 'Product not found or inactive';
  END IF;
  IF p_type IS NULL OR p_type NOT IN ('receive', 'issue', 'adjust')
     OR p_quantity IS NULL OR p_quantity < 0
     OR (p_type <> 'adjust' AND p_quantity = 0) THEN
    RAISE EXCEPTION 'Invalid transaction';
  END IF;
  IF p_type = 'adjust' AND length(trim(coalesce(p_notes, ''))) = 0 THEN
    RAISE EXCEPTION 'Adjustment reason required';
  END IF;

  INSERT INTO public.inventory(product_id) VALUES (p_product)
  ON CONFLICT (product_id) DO NOTHING;
  SELECT * INTO v_stock FROM public.inventory WHERE product_id = p_product FOR UPDATE;
  v_delta := CASE WHEN p_type = 'receive' THEN p_quantity
                  WHEN p_type = 'issue' THEN -p_quantity
                  ELSE p_quantity - v_stock.qty END;
  v_qty := v_stock.qty + v_delta;
  IF v_qty < 0 THEN RAISE EXCEPTION 'Insufficient stock'; END IF;
  v_avg := v_stock.avg_cost;
  v_cost := NULL;
  IF p_type = 'receive' THEN
    IF p_cost IS NULL OR p_cost < 0 THEN RAISE EXCEPTION 'Valid receipt unit cost required'; END IF;
    v_cost := round(p_cost, 4);
    v_avg := round((v_stock.qty * v_stock.avg_cost + p_quantity * v_cost) / v_qty, 4);
  END IF;
  IF v_qty = 0 THEN v_avg := 0; END IF;
  UPDATE public.inventory SET qty = v_qty, avg_cost = v_avg WHERE product_id = p_product;
  INSERT INTO public.stock_movements(
    product_id, movement_type, delta, qty_after, unit_cost, avg_cost_after, reference, notes, actor
  ) VALUES (
    p_product, p_type, v_delta, v_qty, v_cost, v_avg,
    coalesce(p_reference, ''), coalesce(p_notes, ''), auth.uid()
  );
  RETURN jsonb_build_object('qty', v_qty, 'avg_cost', v_avg, 'delta', v_delta);
END;
$function$;
ALTER FUNCTION quote_studio_inventory_private.record_stock_movement(
  uuid, text, integer, numeric, text, text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION quote_studio_inventory_private.record_stock_movement(
  uuid, text, integer, numeric, text, text
) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.record_stock_movement(
  p_product uuid, p_type text, p_quantity integer,
  p_cost numeric DEFAULT NULL, p_reference text DEFAULT '', p_notes text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  PERFORM quote_studio_account_private.require_account_approved();

  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role IN ('owner', 'admin', 'manager')
  ) THEN
    RAISE EXCEPTION 'Inventory change permission required' USING ERRCODE = '42501';
  END IF;
  RETURN quote_studio_inventory_private.record_stock_movement(
    p_product, p_type, p_quantity, p_cost, p_reference, p_notes
  );
END;
$function$;
ALTER FUNCTION public.record_stock_movement(
  uuid, text, integer, numeric, text, text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_stock_movement(
  uuid, text, integer, numeric, text, text
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_stock_movement(
  uuid, text, integer, numeric, text, text
) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.submit_shift_report(p_report uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
declare
  v_report public.shift_reports%rowtype;
  v_task jsonb;
  v_item jsonb;
  v_product_id uuid;
  v_quantity integer;
  v_notes text;
  v_movement_count integer := 0;
begin
  PERFORM quote_studio_account_private.require_account_approved();

  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.profiles
    where id = auth.uid()
      and role in ('owner', 'admin', 'manager', 'supervisor', 'user', 'employee')
  ) then
    raise exception 'Shift submission permission required' using errcode = '42501';
  end if;

  select *
  into v_report
  from public.shift_reports
  where id = p_report
  for update;

  if not found then
    raise exception 'Shift report not found';
  end if;
  if v_report.created_by is distinct from auth.uid() then
    raise exception 'Only your own shift reports may be submitted' using errcode = '42501';
  end if;
  if v_report.status <> 'draft' then
    raise exception 'Only draft shift reports can be submitted';
  end if;
  if jsonb_typeof(v_report.tasks) is distinct from 'array'
     or jsonb_array_length(v_report.tasks) = 0 then
    raise exception 'Add at least one task before submitting';
  end if;

  for v_task in
    select task.value
    from jsonb_array_elements(v_report.tasks) as task(value)
  loop
    if coalesce(length(trim(v_task ->> 'title')), 0) = 0 then
      raise exception 'Each task must have a title';
    end if;
    if jsonb_typeof(v_task -> 'items') is distinct from 'array' then
      raise exception 'Each task must have a product list';
    end if;

    for v_item in
      select item.value
      from jsonb_array_elements(v_task -> 'items') as item(value)
    loop
      if coalesce(v_item ->> 'product_id', '') !~
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
         or coalesce(v_item ->> 'qty', '') !~ '^[1-9][0-9]*$' then
        raise exception 'Each product needs a valid ID and positive whole-number quantity';
      end if;

      v_product_id := (v_item ->> 'product_id')::uuid;
      v_quantity := (v_item ->> 'qty')::integer;

      if not exists (
        select 1
        from public.products
        where id = v_product_id
          and active = true
      ) then
        raise exception 'A report product is no longer active';
      end if;

      v_notes := left(
        'Shift: ' || v_report.shift_name || '; Task: ' || (v_task ->> 'title')
          || case
               when coalesce(v_task ->> 'notes', '') = '' then ''
               else '; ' || (v_task ->> 'notes')
             end,
        4000
      );

      perform quote_studio_inventory_private.record_stock_movement(
        v_product_id,
        'issue',
        v_quantity,
        null::numeric,
        left('Shift report ' || v_report.id::text, 120),
        v_notes
      );
      v_movement_count := v_movement_count + 1;
    end loop;
  end loop;

  update public.shift_reports
  set status = 'submitted',
      submitted_by = auth.uid(),
      submitted_at = now()
  where id = p_report;

  return jsonb_build_object(
    'report_id', p_report,
    'movement_count', v_movement_count,
    'submitted_at', now()
  );
end;
$function$;
ALTER FUNCTION public.submit_shift_report(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.submit_shift_report(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.submit_shift_report(uuid)
  TO authenticated, service_role;

DO $postflight$
BEGIN
  IF pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
       pg_catalog.replace((SELECT p.prosrc FROM pg_catalog.pg_proc p
         WHERE p.oid = to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)')),
         E'\r\n', E'\n'), 'UTF8')), 'hex')
       <> 'a223ec93b9a046b7e1ae59092cf1e07374631e2b69101bbde35ae074bec69da4'
     OR pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
       pg_catalog.replace((SELECT p.prosrc FROM pg_catalog.pg_proc p
         WHERE p.oid = to_regprocedure('public.submit_shift_report(uuid)')),
         E'\r\n', E'\n'), 'UTF8')), 'hex')
       <> '0b7aa4aff1fcc4304ecd8600644e5c3fb2be98e58e641457571255009dc023d6'
     OR NOT pg_catalog.has_function_privilege('authenticated',
       'public.record_stock_movement(uuid,text,integer,numeric,text,text)', 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('service_role',
       'public.record_stock_movement(uuid,text,integer,numeric,text,text)', 'EXECUTE')
     OR pg_catalog.has_function_privilege('anon',
       'public.record_stock_movement(uuid,text,integer,numeric,text,text)', 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('authenticated',
       'public.submit_shift_report(uuid)', 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('service_role',
       'public.submit_shift_report(uuid)', 'EXECUTE')
     OR pg_catalog.has_function_privilege('anon',
       'public.submit_shift_report(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Canonical LIVE compatibility bridge postflight failed';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = to_regprocedure(
      'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
    )
      AND p.proowner = 'postgres'::regrole AND p.prokind = 'f'
      AND NOT p.prosecdef AND p.provolatile = 'v' AND p.proparallel = 'u'
      AND p.pronargdefaults = 3
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = '3bf360ace1cd1e3369543862bdf6df2e1fbbcfe1ca2400c97af89962ac8b5402'
  ) THEN
    RAISE EXCEPTION 'Legacy helper body or security properties differ from reviewed bridge';
  END IF;
END;
$postflight$;
-- <<< END COMPONENT: LIVE compatibility bridge <<<


-- >>> BEGIN COMPONENT: Inventory 2.0 Foundation (supabase/migrations/20261105020000_inventory_2_foundation.sql) >>>
-- Inventory 2.0 additive foundation.
-- STAGING ONLY: prepare for separate review and approval before application.
-- Requires the audited inventory, account-approval, projects, and Repair Tracking
-- migrations. Existing inventory remains legacy_unclassified; it is never
-- silently classified as new.

DO $preflight$
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run this migration as postgres' USING ERRCODE = '42501';
  END IF;
  IF to_regclass('public.inventory') IS NULL
     OR to_regclass('public.stock_movements') IS NULL
     OR to_regclass('public.products') IS NULL
     OR to_regclass('public.device_repairs') IS NULL
     OR to_regclass('public.customers') IS NULL
     OR to_regclass('public.projects') IS NULL
     OR to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)') IS NULL
     OR to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)') IS NULL
     OR to_regprocedure('quote_studio_account_private.is_account_approved()') IS NULL THEN
    RAISE EXCEPTION 'Inventory 2.0 prerequisites are missing';
  END IF;
  IF to_regclass('public.inventory_condition_balances') IS NOT NULL
     OR to_regclass('public.inventory_condition_movements') IS NOT NULL
     OR to_regclass('public.inventory_repair_returns') IS NOT NULL
     OR to_regclass('public.inventory_units') IS NOT NULL
     OR to_regclass('public.inventory_issue_destinations') IS NOT NULL
     OR to_regclass('public.inventory_installations') IS NOT NULL
     OR to_regprocedure('public.record_condition_stock_movement(uuid,text,text,integer,numeric,text,text,text)') IS NOT NULL
     OR to_regprocedure('public.record_condition_stock_issue(uuid,text,integer,text,text,text,uuid,uuid,text,text,text)') IS NOT NULL
     OR to_regprocedure('public.transfer_condition_stock(uuid,text,text,integer,text,text)') IS NOT NULL
     OR to_regprocedure('public.record_serialized_condition_receipt(uuid,text,text,numeric,text,text)') IS NOT NULL
     OR to_regprocedure('public.record_serialized_condition_issue(uuid,text,text,text,uuid,uuid,text,text,text)') IS NOT NULL
     OR to_regprocedure('public.receive_repair_inventory(uuid)') IS NOT NULL
     OR to_regprocedure('public.set_repair_inventory_inspection(uuid,text,text)') IS NOT NULL THEN
    RAISE EXCEPTION 'Inventory 2.0 objects already exist; inspect before proceeding';
  END IF;
END;
$preflight$;

CREATE TABLE public.inventory_condition_balances (
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  condition text NOT NULL CHECK (
    condition IN ('new', 'refurbished', 'inspection_hold', 'legacy_unclassified')
  ),
  qty integer NOT NULL DEFAULT 0 CHECK (qty >= 0),
  avg_cost numeric(14,4) CHECK (avg_cost IS NULL OR avg_cost >= 0),
  cost_status text NOT NULL DEFAULT 'unknown' CHECK (
    cost_status IN ('verified', 'unknown', 'mixed')
  ),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (product_id, condition),
  CHECK (qty = 0 OR cost_status IN ('verified', 'unknown', 'mixed'))
);
ALTER TABLE public.inventory_condition_balances OWNER TO postgres;
ALTER TABLE public.inventory_condition_balances ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.inventory_repair_returns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  repair_id uuid NOT NULL UNIQUE REFERENCES public.device_repairs(id) ON DELETE RESTRICT,
  product_id uuid REFERENCES public.products(id) ON DELETE SET NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  received_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  inspection_status text NOT NULL DEFAULT 'pending' CHECK (
    inspection_status IN ('pending', 'approved', 'rejected')
  ),
  inspected_at timestamptz,
  inspected_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  rejection_reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (inspection_status = 'pending' AND inspected_at IS NULL AND inspected_by IS NULL)
    OR (inspection_status = 'approved' AND inspected_at IS NOT NULL AND inspected_by IS NOT NULL)
    OR (inspection_status = 'rejected' AND inspected_at IS NOT NULL AND inspected_by IS NOT NULL
        AND length(trim(coalesce(rejection_reason, ''))) > 0)
  )
);
ALTER TABLE public.inventory_repair_returns OWNER TO postgres;
ALTER TABLE public.inventory_repair_returns ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.inventory_issue_destinations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  destination_type text NOT NULL CHECK (
    destination_type IN ('customer', 'project', 'equipment', 'production_line', 'location')
  ),
  customer_id uuid REFERENCES public.customers(id) ON DELETE SET NULL,
  project_id uuid REFERENCES public.projects(id) ON DELETE SET NULL,
  equipment_reference text,
  production_line text,
  location_text text,
  customer_name_snapshot text,
  project_name_snapshot text,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (destination_type = 'customer' AND customer_id IS NOT NULL)
    OR (destination_type = 'project' AND project_id IS NOT NULL)
    OR (destination_type = 'equipment' AND length(trim(coalesce(equipment_reference, ''))) > 0)
    OR (destination_type = 'production_line' AND length(trim(coalesce(production_line, ''))) > 0)
    OR (destination_type = 'location' AND length(trim(coalesce(location_text, ''))) > 0)
  )
);
ALTER TABLE public.inventory_issue_destinations OWNER TO postgres;
ALTER TABLE public.inventory_issue_destinations ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.inventory_condition_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  condition text NOT NULL CHECK (
    condition IN ('new', 'refurbished', 'inspection_hold', 'legacy_unclassified')
  ),
  movement_type text NOT NULL CHECK (
    movement_type IN (
      'receive', 'issue', 'adjust', 'transfer_in', 'transfer_out',
      'repair_return', 'inspection_approve'
    )
  ),
  delta integer NOT NULL CHECK (delta <> 0),
  qty_after integer NOT NULL CHECK (qty_after >= 0),
  unit_cost numeric(14,4) CHECK (unit_cost IS NULL OR unit_cost >= 0),
  cost_status text NOT NULL CHECK (cost_status IN ('verified', 'unknown', 'mixed')),
  avg_cost_after numeric(14,4) CHECK (avg_cost_after IS NULL OR avg_cost_after >= 0),
  reference text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  stock_movement_id uuid UNIQUE REFERENCES public.stock_movements(id) ON DELETE RESTRICT,
  repair_return_id uuid REFERENCES public.inventory_repair_returns(id) ON DELETE RESTRICT,
  transfer_group_id uuid,
  destination_id uuid REFERENCES public.inventory_issue_destinations(id) ON DELETE RESTRICT,
  actor uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (movement_type <> 'repair_return' OR repair_return_id IS NOT NULL),
  CHECK (movement_type NOT IN ('transfer_in', 'transfer_out') OR transfer_group_id IS NOT NULL)
);
ALTER TABLE public.inventory_condition_movements OWNER TO postgres;
ALTER TABLE public.inventory_condition_movements ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.inventory_units (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  serial_number text,
  condition text NOT NULL CHECK (
    condition IN ('new', 'refurbished', 'inspection_hold', 'legacy_unclassified')
  ),
  status text NOT NULL CHECK (status IN ('available', 'issued', 'installed', 'retired', 'inspection_hold')),
  unit_cost numeric(14,4) CHECK (unit_cost IS NULL OR unit_cost >= 0),
  source_movement_id uuid REFERENCES public.inventory_condition_movements(id) ON DELETE RESTRICT,
  source_repair_return_id uuid UNIQUE REFERENCES public.inventory_repair_returns(id) ON DELETE RESTRICT,
  received_at timestamptz NOT NULL DEFAULT now(),
  retired_at timestamptz,
  CHECK (serial_number IS NULL OR length(trim(serial_number)) BETWEEN 1 AND 160),
  CHECK ((status = 'retired' AND retired_at IS NOT NULL) OR status <> 'retired')
);
ALTER TABLE public.inventory_units OWNER TO postgres;
ALTER TABLE public.inventory_units ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.inventory_installations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  inventory_unit_id uuid NOT NULL REFERENCES public.inventory_units(id) ON DELETE RESTRICT,
  destination_id uuid NOT NULL REFERENCES public.inventory_issue_destinations(id) ON DELETE RESTRICT,
  installed_at timestamptz NOT NULL DEFAULT now(),
  installed_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  removed_at timestamptz,
  removed_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  removal_reason text,
  CHECK (
    (removed_at IS NULL AND removed_by IS NULL)
    OR (removed_at IS NOT NULL AND removed_by IS NOT NULL)
  )
);
ALTER TABLE public.inventory_installations OWNER TO postgres;
ALTER TABLE public.inventory_installations ENABLE ROW LEVEL SECURITY;

CREATE UNIQUE INDEX inventory_units_product_serial_key
  ON public.inventory_units(product_id, lower(btrim(serial_number)))
  WHERE serial_number IS NOT NULL;
CREATE INDEX inventory_units_product_condition_idx
  ON public.inventory_units(product_id, condition, status);
CREATE INDEX inventory_condition_movements_product_date_idx
  ON public.inventory_condition_movements(product_id, created_at DESC);
CREATE INDEX inventory_condition_movements_repair_return_idx
  ON public.inventory_condition_movements(repair_return_id)
  WHERE repair_return_id IS NOT NULL;
CREATE INDEX inventory_repair_returns_product_idx
  ON public.inventory_repair_returns(product_id)
  WHERE product_id IS NOT NULL;
CREATE UNIQUE INDEX inventory_installations_active_unit_key
  ON public.inventory_installations(inventory_unit_id)
  WHERE removed_at IS NULL;

-- Existing balances are preserved exactly in inventory and represented in the
-- authoritative condition table as legacy_unclassified. A positive legacy
-- balance with avg_cost = 0 remains cost-unknown because the old schema could
-- not distinguish unknown from verified zero.
INSERT INTO public.inventory_condition_balances (
  product_id, condition, qty, avg_cost, cost_status
)
SELECT
  product_id,
  'legacy_unclassified',
  qty,
  CASE WHEN qty = 0 OR avg_cost > 0 THEN avg_cost ELSE NULL END,
  CASE WHEN qty = 0 OR avg_cost > 0 THEN 'verified' ELSE 'unknown' END
FROM public.inventory;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE
  ON public.inventory, public.stock_movements
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.inventory_condition_balances,
  public.inventory_condition_movements,
  public.inventory_repair_returns,
  public.inventory_units,
  public.inventory_issue_destinations,
  public.inventory_installations
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.inventory_condition_balances,
  public.inventory_condition_movements,
  public.inventory_repair_returns,
  public.inventory_units,
  public.inventory_issue_destinations,
  public.inventory_installations TO authenticated;

CREATE POLICY inventory_condition_balances_approved_read
  ON public.inventory_condition_balances FOR SELECT TO authenticated
  USING (quote_studio_account_private.is_account_approved());
CREATE POLICY inventory_condition_movements_approved_read
  ON public.inventory_condition_movements FOR SELECT TO authenticated
  USING (quote_studio_account_private.is_account_approved());
CREATE POLICY inventory_repair_returns_approved_read
  ON public.inventory_repair_returns FOR SELECT TO authenticated
  USING (quote_studio_account_private.is_account_approved());
CREATE POLICY inventory_units_approved_read
  ON public.inventory_units FOR SELECT TO authenticated
  USING (quote_studio_account_private.is_account_approved());
CREATE POLICY inventory_issue_destinations_approved_read
  ON public.inventory_issue_destinations FOR SELECT TO authenticated
  USING (quote_studio_account_private.is_account_approved());
CREATE POLICY inventory_installations_approved_read
  ON public.inventory_installations FOR SELECT TO authenticated
  USING (quote_studio_account_private.is_account_approved());

CREATE OR REPLACE FUNCTION quote_studio_inventory_private.apply_condition_movement(
  p_product uuid,
  p_condition text,
  p_movement_type text,
  p_quantity integer,
  p_cost numeric,
  p_cost_status text,
  p_reference text,
  p_notes text,
  p_stock_movement_id uuid DEFAULT NULL,
  p_repair_return_id uuid DEFAULT NULL,
  p_destination_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_balance public.inventory_condition_balances%rowtype;
  v_delta integer;
  v_qty integer;
  v_avg numeric(14,4);
  v_status text;
  v_cost numeric(14,4);
  v_ledger_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Login required' USING ERRCODE = '42501'; END IF;
  IF p_condition NOT IN ('new', 'refurbished', 'inspection_hold', 'legacy_unclassified')
     OR p_movement_type NOT IN ('receive', 'issue', 'adjust', 'repair_return')
     OR p_quantity IS NULL OR p_quantity < 0
     OR (p_movement_type <> 'adjust' AND p_quantity = 0)
     OR p_cost_status NOT IN ('verified', 'unknown', 'mixed') THEN
    RAISE EXCEPTION 'Invalid condition inventory transaction' USING ERRCODE = '22023';
  END IF;
  IF p_movement_type = 'receive' AND (p_cost IS NULL OR p_cost < 0 OR p_cost_status <> 'verified') THEN
    RAISE EXCEPTION 'Verified receipt cost required' USING ERRCODE = '22023';
  END IF;
  IF p_movement_type = 'repair_return' AND p_repair_return_id IS NULL THEN
    RAISE EXCEPTION 'Repair return reference required' USING ERRCODE = '22023';
  END IF;
  IF p_movement_type = 'adjust' AND length(trim(coalesce(p_notes, ''))) = 0 THEN
    RAISE EXCEPTION 'Adjustment reason required' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.products WHERE id = p_product AND active = true
  ) THEN
    RAISE EXCEPTION 'Product not found or inactive' USING ERRCODE = '23503';
  END IF;

  INSERT INTO public.inventory_condition_balances(product_id, condition)
  VALUES (p_product, p_condition)
  ON CONFLICT (product_id, condition) DO NOTHING;
  SELECT * INTO v_balance
  FROM public.inventory_condition_balances
  WHERE product_id = p_product AND condition = p_condition
  FOR UPDATE;

  v_delta := CASE
    WHEN p_movement_type IN ('receive', 'repair_return') THEN p_quantity
    WHEN p_movement_type = 'issue' THEN -p_quantity
    ELSE p_quantity - v_balance.qty
  END;
  v_qty := v_balance.qty + v_delta;
  IF v_qty < 0 THEN RAISE EXCEPTION 'Insufficient condition stock' USING ERRCODE = '22023'; END IF;

  v_avg := v_balance.avg_cost;
  v_status := v_balance.cost_status;
  v_cost := CASE WHEN p_cost IS NULL THEN NULL ELSE round(p_cost, 4) END;

  IF p_movement_type = 'receive' THEN
    IF v_balance.qty = 0 THEN
      v_avg := v_cost;
      v_status := 'verified';
    ELSIF v_balance.cost_status = 'verified' THEN
      v_avg := round((v_balance.qty * v_balance.avg_cost + p_quantity * v_cost) / v_qty, 4);
      v_status := 'verified';
    ELSE
      v_avg := NULL;
      v_status := 'mixed';
    END IF;
  ELSIF p_movement_type = 'repair_return' THEN
    v_avg := NULL;
    v_status := CASE WHEN v_balance.qty = 0 THEN 'unknown' ELSE 'mixed' END;
  ELSIF v_qty = 0 THEN
    v_avg := CASE WHEN v_status = 'verified' THEN 0 ELSE NULL END;
  END IF;

  UPDATE public.inventory_condition_balances
  SET qty = v_qty, avg_cost = v_avg, cost_status = v_status, updated_at = now()
  WHERE product_id = p_product AND condition = p_condition;

  INSERT INTO public.inventory_condition_movements(
    product_id, condition, movement_type, delta, qty_after, unit_cost,
    cost_status, avg_cost_after, reference, notes, stock_movement_id,
    repair_return_id, destination_id, actor
  ) VALUES (
    p_product, p_condition, p_movement_type, v_delta, v_qty, v_cost,
    v_status, v_avg, coalesce(p_reference, ''), coalesce(p_notes, ''),
    p_stock_movement_id, p_repair_return_id, p_destination_id, auth.uid()
  ) RETURNING id INTO v_ledger_id;
  RETURN jsonb_build_object(
    'product_id', p_product, 'condition', p_condition,
    'qty', v_qty, 'avg_cost', v_avg, 'cost_status', v_status, 'delta', v_delta,
    'ledger_id', v_ledger_id
  );
END;
$function$;
ALTER FUNCTION quote_studio_inventory_private.apply_condition_movement(
  uuid, text, text, integer, numeric, text, text, text, uuid, uuid, uuid
) OWNER TO postgres;
REVOKE ALL ON FUNCTION quote_studio_inventory_private.apply_condition_movement(
  uuid, text, text, integer, numeric, text, text, text, uuid, uuid, uuid
) FROM PUBLIC, anon, authenticated, service_role;

-- Compatibility wrapper: old inventory operations remain legacy_unclassified.
-- The condition table is authoritative; inventory is updated only as its
-- compatibility projection for this legacy workflow.
CREATE OR REPLACE FUNCTION quote_studio_inventory_private.record_stock_movement(
  p_product uuid, p_type text, p_quantity integer,
  p_cost numeric DEFAULT NULL, p_reference text DEFAULT '', p_notes text DEFAULT '',
  p_destination_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_stock public.inventory%rowtype;
  v_balance public.inventory_condition_balances%rowtype;
  v_delta integer;
  v_qty integer;
  v_avg numeric(14,4);
  v_movement uuid;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Login required'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.products WHERE id = p_product AND active = true
  ) THEN
    RAISE EXCEPTION 'Product not found or inactive';
  END IF;
  IF p_type IS NULL OR p_type NOT IN ('receive', 'issue', 'adjust')
     OR p_quantity IS NULL OR p_quantity < 0
     OR (p_type <> 'adjust' AND p_quantity = 0) THEN
    RAISE EXCEPTION 'Invalid transaction';
  END IF;
  IF p_type = 'adjust' AND length(trim(coalesce(p_notes, ''))) = 0 THEN
    RAISE EXCEPTION 'Adjustment reason required';
  END IF;
  SELECT * INTO v_stock FROM public.inventory WHERE product_id = p_product FOR UPDATE;
  IF NOT FOUND THEN
    INSERT INTO public.inventory(product_id) VALUES (p_product);
    SELECT * INTO v_stock FROM public.inventory WHERE product_id = p_product FOR UPDATE;
  END IF;
  INSERT INTO public.inventory_condition_balances(product_id, condition)
  VALUES (p_product, 'legacy_unclassified')
  ON CONFLICT (product_id, condition) DO NOTHING;
  SELECT * INTO v_balance
  FROM public.inventory_condition_balances
  WHERE product_id = p_product AND condition = 'legacy_unclassified'
  FOR UPDATE;
  IF p_type = 'receive' AND v_balance.qty > 0 AND v_balance.cost_status <> 'verified' THEN
    RAISE EXCEPTION 'Legacy stock cost basis requires reconciliation before receiving';
  END IF;

  v_delta := CASE WHEN p_type = 'receive' THEN p_quantity
                  WHEN p_type = 'issue' THEN -p_quantity
                  ELSE p_quantity - v_stock.qty END;
  v_qty := v_stock.qty + v_delta;
  IF v_qty < 0 THEN RAISE EXCEPTION 'Insufficient stock'; END IF;
  v_avg := v_stock.avg_cost;
  IF p_type = 'receive' THEN
    IF p_cost IS NULL OR p_cost < 0 THEN RAISE EXCEPTION 'Valid receipt unit cost required'; END IF;
    v_avg := round((v_stock.qty * v_stock.avg_cost + p_quantity * round(p_cost, 4)) / v_qty, 4);
  END IF;
  IF v_qty = 0 THEN v_avg := 0; END IF;

  v_movement := gen_random_uuid();
  INSERT INTO public.stock_movements(
    id, product_id, movement_type, delta, qty_after, unit_cost,
    avg_cost_after, reference, notes, actor
  ) VALUES (
    v_movement, p_product, p_type, v_delta, v_qty,
    CASE WHEN p_type = 'receive' THEN round(p_cost, 4) ELSE NULL END,
    v_avg, coalesce(p_reference, ''), coalesce(p_notes, ''), auth.uid()
  );
  PERFORM quote_studio_inventory_private.apply_condition_movement(
    p_product, 'legacy_unclassified', p_type, p_quantity, p_cost,
    CASE WHEN p_type = 'receive' THEN 'verified' ELSE v_balance.cost_status END,
    p_reference, p_notes, v_movement, NULL, p_destination_id
  );
  UPDATE public.inventory
  SET qty = v_qty, avg_cost = v_avg
  WHERE product_id = p_product;
  RETURN jsonb_build_object('qty', v_qty, 'avg_cost', v_avg, 'delta', v_delta);
END;
$function$;
ALTER FUNCTION quote_studio_inventory_private.record_stock_movement(
  uuid, text, integer, numeric, text, text, uuid
) OWNER TO postgres;
REVOKE ALL ON FUNCTION quote_studio_inventory_private.record_stock_movement(
  uuid, text, integer, numeric, text, text, uuid
) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION quote_studio_inventory_private.record_stock_movement(
  p_product uuid, p_type text, p_quantity integer,
  p_cost numeric DEFAULT NULL, p_reference text DEFAULT '', p_notes text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  RETURN quote_studio_inventory_private.record_stock_movement(
    p_product, p_type, p_quantity, p_cost, p_reference, p_notes, NULL
  );
END;
$function$;
ALTER FUNCTION quote_studio_inventory_private.record_stock_movement(
  uuid, text, integer, numeric, text, text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION quote_studio_inventory_private.record_stock_movement(
  uuid, text, integer, numeric, text, text
) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.record_condition_stock_movement(
  p_product uuid,
  p_condition text,
  p_type text,
  p_quantity integer,
  p_cost numeric DEFAULT NULL,
  p_cost_status text DEFAULT 'verified',
  p_reference text DEFAULT '',
  p_notes text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF auth.uid() IS NULL
     OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = auth.uid() AND role IN ('owner', 'admin', 'manager')
     ) THEN
    RAISE EXCEPTION 'Inventory change permission required' USING ERRCODE = '42501';
  END IF;
  IF p_condition = 'legacy_unclassified' THEN
    RETURN public.record_stock_movement(
      p_product, p_type, p_quantity, p_cost, p_reference, p_notes
    );
  END IF;
  RETURN quote_studio_inventory_private.apply_condition_movement(
    p_product, p_condition, p_type, p_quantity, p_cost, p_cost_status,
    p_reference, p_notes
  );
END;
$function$;
ALTER FUNCTION public.record_condition_stock_movement(
  uuid, text, text, integer, numeric, text, text, text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_condition_stock_movement(
  uuid, text, text, integer, numeric, text, text, text
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.record_condition_stock_movement(
  uuid, text, text, integer, numeric, text, text, text
) TO authenticated;

CREATE FUNCTION public.record_serialized_condition_receipt(
  p_product uuid,
  p_condition text,
  p_serial_number text,
  p_unit_cost numeric,
  p_reference text DEFAULT '',
  p_notes text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_result jsonb;
  v_unit uuid;
BEGIN
  IF auth.uid() IS NULL
     OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = auth.uid() AND role IN ('owner', 'admin', 'manager')
     ) THEN
    RAISE EXCEPTION 'Inventory change permission required' USING ERRCODE = '42501';
  END IF;
  IF p_condition NOT IN ('new', 'refurbished')
     OR length(trim(coalesce(p_serial_number, ''))) = 0 THEN
    RAISE EXCEPTION 'Serialized receipt requires New or Refurbished condition and a serial number';
  END IF;
  v_result := public.record_condition_stock_movement(
    p_product, p_condition, 'receive', 1, p_unit_cost, 'verified',
    p_reference, p_notes
  );
  INSERT INTO public.inventory_units(
    product_id, serial_number, condition, status, unit_cost, source_movement_id
  ) VALUES (
    p_product, trim(p_serial_number), p_condition, 'available',
    round(p_unit_cost, 4), (v_result ->> 'ledger_id')::uuid
  ) RETURNING id INTO v_unit;
  RETURN v_result || jsonb_build_object(
    'unit_id', v_unit, 'serial_number', trim(p_serial_number)
  );
END;
$function$;
ALTER FUNCTION public.record_serialized_condition_receipt(
  uuid, text, text, numeric, text, text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_serialized_condition_receipt(
  uuid, text, text, numeric, text, text
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.record_serialized_condition_receipt(
  uuid, text, text, numeric, text, text
) TO authenticated;

CREATE FUNCTION public.transfer_condition_stock(
  p_product uuid,
  p_from_condition text,
  p_to_condition text,
  p_quantity integer,
  p_reference text DEFAULT '',
  p_notes text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_source public.inventory_condition_balances%rowtype;
  v_target public.inventory_condition_balances%rowtype;
  v_group uuid := gen_random_uuid();
  v_target_avg numeric(14,4);
  v_target_status text;
BEGIN
  IF auth.uid() IS NULL
     OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = auth.uid() AND role IN ('owner', 'admin', 'manager')
     ) THEN
    RAISE EXCEPTION 'Inventory transfer permission required' USING ERRCODE = '42501';
  END IF;
  IF p_from_condition NOT IN ('new', 'refurbished', 'inspection_hold', 'legacy_unclassified')
     OR p_to_condition NOT IN ('new', 'refurbished', 'inspection_hold', 'legacy_unclassified')
     OR p_from_condition = 'legacy_unclassified'
     OR p_to_condition = 'legacy_unclassified'
     OR p_from_condition = p_to_condition
     OR p_quantity IS NULL OR p_quantity < 1
     OR length(trim(coalesce(p_notes, ''))) = 0 THEN
    RAISE EXCEPTION 'Invalid condition transfer';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.products WHERE id = p_product AND active = true
  ) THEN
    RAISE EXCEPTION 'Product not found or inactive';
  END IF;
  INSERT INTO public.inventory_condition_balances(product_id, condition)
  VALUES (p_product, p_from_condition), (p_product, p_to_condition)
  ON CONFLICT (product_id, condition) DO NOTHING;
  PERFORM 1
  FROM public.inventory_condition_balances
  WHERE product_id = p_product
    AND condition IN (p_from_condition, p_to_condition)
  ORDER BY condition
  FOR UPDATE;
  SELECT * INTO v_source
  FROM public.inventory_condition_balances
  WHERE product_id = p_product AND condition = p_from_condition;
  SELECT * INTO v_target
  FROM public.inventory_condition_balances
  WHERE product_id = p_product AND condition = p_to_condition;
  IF v_source.qty < p_quantity THEN
    RAISE EXCEPTION 'Insufficient condition stock';
  END IF;
  IF v_target.qty = 0 THEN
    v_target_avg := v_source.avg_cost;
    v_target_status := v_source.cost_status;
  ELSIF v_target.cost_status = 'verified' AND v_source.cost_status = 'verified' THEN
    v_target_avg := round(
      (v_target.qty * v_target.avg_cost + p_quantity * v_source.avg_cost)
      / (v_target.qty + p_quantity), 4
    );
    v_target_status := 'verified';
  ELSE
    v_target_avg := NULL;
    v_target_status := 'mixed';
  END IF;
  UPDATE public.inventory_condition_balances
  SET qty = qty - p_quantity,
      avg_cost = CASE WHEN qty = p_quantity AND cost_status = 'verified' THEN 0 ELSE avg_cost END,
      updated_at = now()
  WHERE product_id = p_product AND condition = p_from_condition;
  UPDATE public.inventory_condition_balances
  SET qty = qty + p_quantity, avg_cost = v_target_avg,
      cost_status = v_target_status, updated_at = now()
  WHERE product_id = p_product AND condition = p_to_condition;
  INSERT INTO public.inventory_condition_movements(
    product_id, condition, movement_type, delta, qty_after, cost_status,
    avg_cost_after, reference, notes, transfer_group_id, actor
  ) VALUES
    (p_product, p_from_condition, 'transfer_out', -p_quantity,
     v_source.qty - p_quantity, v_source.cost_status,
     CASE WHEN v_source.qty = p_quantity AND v_source.cost_status = 'verified'
       THEN 0 ELSE v_source.avg_cost END,
     coalesce(p_reference, ''), p_notes, v_group, auth.uid()),
    (p_product, p_to_condition, 'transfer_in', p_quantity,
     v_target.qty + p_quantity, v_target_status, v_target_avg,
     coalesce(p_reference, ''), p_notes, v_group, auth.uid());
  RETURN jsonb_build_object(
    'product_id', p_product, 'from_condition', p_from_condition,
    'to_condition', p_to_condition, 'quantity', p_quantity,
    'transfer_group_id', v_group
  );
END;
$function$;
ALTER FUNCTION public.transfer_condition_stock(
  uuid, text, text, integer, text, text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.transfer_condition_stock(
  uuid, text, text, integer, text, text
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.transfer_condition_stock(
  uuid, text, text, integer, text, text
) TO authenticated;

CREATE FUNCTION public.record_condition_stock_issue(
  p_product uuid,
  p_condition text,
  p_quantity integer,
  p_reference text DEFAULT '',
  p_notes text DEFAULT '',
  p_destination_type text DEFAULT NULL,
  p_customer_id uuid DEFAULT NULL,
  p_project_id uuid DEFAULT NULL,
  p_equipment_reference text DEFAULT NULL,
  p_production_line text DEFAULT NULL,
  p_location_text text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_destination uuid;
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL
     OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = auth.uid() AND role IN ('owner', 'admin', 'manager')
     ) THEN
    RAISE EXCEPTION 'Inventory change permission required' USING ERRCODE = '42501';
  END IF;
  IF p_quantity IS NULL OR p_quantity < 1 THEN
    RAISE EXCEPTION 'Issue quantity must be positive';
  END IF;
  IF p_destination_type IS NOT NULL THEN
    INSERT INTO public.inventory_issue_destinations(
      destination_type, customer_id, project_id, equipment_reference,
      production_line, location_text, customer_name_snapshot,
      project_name_snapshot, created_by
    )
    SELECT
      p_destination_type, p_customer_id, p_project_id, p_equipment_reference,
      p_production_line, p_location_text, customer.name, project.name, auth.uid()
    FROM (SELECT 1) AS required_row
    LEFT JOIN public.customers AS customer ON customer.id = p_customer_id
    LEFT JOIN public.projects AS project ON project.id = p_project_id
    RETURNING id INTO v_destination;
  END IF;
  IF p_condition = 'legacy_unclassified' THEN
    RETURN quote_studio_inventory_private.record_stock_movement(
      p_product, 'issue', p_quantity, NULL, p_reference, p_notes, v_destination
    );
  END IF;
  v_result := quote_studio_inventory_private.apply_condition_movement(
    p_product, p_condition, 'issue', p_quantity, NULL, 'unknown',
    p_reference, p_notes, NULL, NULL, v_destination
  );
  RETURN v_result || jsonb_build_object('destination_id', v_destination);
END;
$function$;
ALTER FUNCTION public.record_condition_stock_issue(
  uuid, text, integer, text, text, text, uuid, uuid, text, text, text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_condition_stock_issue(
  uuid, text, integer, text, text, text, uuid, uuid, text, text, text
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.record_condition_stock_issue(
  uuid, text, integer, text, text, text, uuid, uuid, text, text, text
) TO authenticated;

CREATE FUNCTION public.record_serialized_condition_issue(
  p_unit uuid,
  p_reference text DEFAULT '',
  p_notes text DEFAULT '',
  p_destination_type text DEFAULT NULL,
  p_customer_id uuid DEFAULT NULL,
  p_project_id uuid DEFAULT NULL,
  p_equipment_reference text DEFAULT NULL,
  p_production_line text DEFAULT NULL,
  p_location_text text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_unit public.inventory_units%rowtype;
  v_result jsonb;
  v_destination uuid;
BEGIN
  IF auth.uid() IS NULL
     OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = auth.uid() AND role IN ('owner', 'admin', 'manager')
     ) THEN
    RAISE EXCEPTION 'Inventory change permission required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_unit FROM public.inventory_units
  WHERE id = p_unit
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Serialized inventory unit not found'; END IF;
  IF v_unit.serial_number IS NULL THEN
    RAISE EXCEPTION 'Serialized issue requires a serial number';
  END IF;
  IF v_unit.status <> 'available' THEN
    RAISE EXCEPTION 'Serialized inventory unit is not available';
  END IF;
  v_result := public.record_condition_stock_issue(
    v_unit.product_id, v_unit.condition, 1, p_reference, p_notes,
    p_destination_type, p_customer_id, p_project_id, p_equipment_reference,
    p_production_line, p_location_text
  );
  v_destination := NULLIF(v_result ->> 'destination_id', '')::uuid;
  IF v_destination IS NOT NULL THEN
    INSERT INTO public.inventory_installations(
      inventory_unit_id, destination_id, installed_by
    ) VALUES (p_unit, v_destination, auth.uid());
    UPDATE public.inventory_units
    SET status = 'installed'
    WHERE id = p_unit;
  ELSE
    UPDATE public.inventory_units
    SET status = 'issued'
    WHERE id = p_unit;
  END IF;
  RETURN v_result || jsonb_build_object(
    'unit_id', p_unit, 'serial_number', v_unit.serial_number
  );
END;
$function$;
ALTER FUNCTION public.record_serialized_condition_issue(
  uuid, text, text, text, uuid, uuid, text, text, text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_serialized_condition_issue(
  uuid, text, text, text, uuid, uuid, text, text, text
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.record_serialized_condition_issue(
  uuid, text, text, text, uuid, uuid, text, text, text
) TO authenticated;

CREATE FUNCTION public.receive_repair_inventory(p_repair uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_repair public.device_repairs%rowtype;
  v_return public.inventory_repair_returns%rowtype;
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL
     OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = auth.uid() AND role IN ('owner', 'admin', 'manager', 'supervisor')
     ) THEN
    RAISE EXCEPTION 'Repair inventory permission required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_repair FROM public.device_repairs WHERE id = p_repair FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Repair not found'; END IF;
  SELECT * INTO v_return
  FROM public.inventory_repair_returns
  WHERE repair_id = p_repair
  FOR UPDATE;
  IF FOUND THEN
    RETURN jsonb_build_object(
      'return_id', v_return.id, 'repair_id', v_return.repair_id,
      'inspection_status', v_return.inspection_status, 'idempotent', true
    );
  END IF;
  IF v_repair.status <> 'received' THEN
    RAISE EXCEPTION 'Only repairs in received status can enter inspection hold';
  END IF;
  IF v_repair.product_id IS NULL THEN
    RAISE EXCEPTION 'Repair must be linked to an active product before inventory receipt';
  END IF;

  INSERT INTO public.inventory_repair_returns(repair_id, product_id, received_by)
  VALUES (p_repair, v_repair.product_id, auth.uid())
  RETURNING * INTO v_return;
  v_result := quote_studio_inventory_private.apply_condition_movement(
    v_repair.product_id, 'inspection_hold', 'repair_return', 1, NULL, 'unknown',
    v_repair.repair_number, 'Repair return received into inspection hold',
    NULL, v_return.id, NULL
  );
  RETURN jsonb_build_object(
    'return_id', v_return.id, 'repair_id', p_repair,
    'inspection_status', 'pending', 'inventory', v_result, 'idempotent', false
  );
END;
$function$;
ALTER FUNCTION public.receive_repair_inventory(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.receive_repair_inventory(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.receive_repair_inventory(uuid) TO authenticated;

CREATE FUNCTION public.set_repair_inventory_inspection(
  p_return uuid, p_decision text, p_rejection_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_return public.inventory_repair_returns%rowtype;
  v_source public.inventory_condition_balances%rowtype;
  v_target public.inventory_condition_balances%rowtype;
  v_group uuid := gen_random_uuid();
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL
     OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = auth.uid() AND role IN ('owner', 'admin', 'manager')
     ) THEN
    RAISE EXCEPTION 'Inspection approval permission required' USING ERRCODE = '42501';
  END IF;
  IF p_decision NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'Inspection decision must be approved or rejected';
  END IF;
  SELECT * INTO v_return FROM public.inventory_repair_returns
  WHERE id = p_return FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Repair inventory return not found'; END IF;
  IF v_return.inspection_status <> 'pending' THEN
    IF v_return.inspection_status = p_decision THEN
      RETURN jsonb_build_object('return_id', p_return, 'inspection_status', p_decision, 'idempotent', true);
    END IF;
    RAISE EXCEPTION 'Inspection decision is already final';
  END IF;

  IF p_decision = 'rejected' THEN
    IF length(trim(coalesce(p_rejection_reason, ''))) = 0 THEN
      RAISE EXCEPTION 'Rejection reason required';
    END IF;
    UPDATE public.inventory_repair_returns
    SET inspection_status = 'rejected', inspected_at = now(), inspected_by = auth.uid(),
        rejection_reason = trim(p_rejection_reason)
    WHERE id = p_return;
    RETURN jsonb_build_object('return_id', p_return, 'inspection_status', 'rejected', 'idempotent', false);
  END IF;

  SELECT * INTO v_source FROM public.inventory_condition_balances
  WHERE product_id = v_return.product_id AND condition = 'inspection_hold'
  FOR UPDATE;
  IF NOT FOUND OR v_source.qty < 1 THEN
    RAISE EXCEPTION 'Inspection hold balance is missing';
  END IF;
  INSERT INTO public.inventory_condition_balances(product_id, condition)
  VALUES (v_return.product_id, 'refurbished')
  ON CONFLICT (product_id, condition) DO NOTHING;
  SELECT * INTO v_target FROM public.inventory_condition_balances
  WHERE product_id = v_return.product_id AND condition = 'refurbished'
  FOR UPDATE;

  UPDATE public.inventory_condition_balances
  SET qty = v_source.qty - 1, updated_at = now(),
      avg_cost = CASE WHEN v_source.qty = 1 AND v_source.cost_status = 'verified' THEN 0 ELSE v_source.avg_cost END,
      cost_status = CASE WHEN v_source.qty = 1 THEN v_source.cost_status ELSE v_source.cost_status END
  WHERE product_id = v_return.product_id AND condition = 'inspection_hold';
  UPDATE public.inventory_condition_balances
  SET qty = v_target.qty + 1,
      avg_cost = CASE
        WHEN v_source.cost_status = 'verified' AND v_target.cost_status = 'verified'
          THEN round((v_target.qty * v_target.avg_cost + v_source.avg_cost) / (v_target.qty + 1), 4)
        ELSE NULL
      END,
      cost_status = CASE
        WHEN v_source.cost_status = 'verified' AND v_target.cost_status = 'verified' THEN 'verified'
        WHEN v_target.qty = 0 THEN v_source.cost_status
        ELSE 'mixed'
      END,
      updated_at = now()
  WHERE product_id = v_return.product_id AND condition = 'refurbished';
  INSERT INTO public.inventory_condition_movements(
    product_id, condition, movement_type, delta, qty_after, unit_cost,
    cost_status, avg_cost_after, reference, notes, transfer_group_id, actor
  ) VALUES
    (v_return.product_id, 'inspection_hold', 'transfer_out', -1, v_source.qty - 1,
     NULL, v_source.cost_status,
     CASE WHEN v_source.qty = 1 AND v_source.cost_status = 'verified' THEN 0 ELSE v_source.avg_cost END,
     'Repair return inspection', 'Approved for refurbished stock', v_group, auth.uid()),
    (v_return.product_id, 'refurbished', 'transfer_in', 1, v_target.qty + 1,
     NULL,
     CASE
       WHEN v_source.cost_status = 'verified' AND v_target.cost_status = 'verified' THEN 'verified'
       WHEN v_target.qty = 0 THEN v_source.cost_status
       ELSE 'mixed'
     END,
     CASE
       WHEN v_source.cost_status = 'verified' AND v_target.cost_status = 'verified'
         THEN round((v_target.qty * v_target.avg_cost + v_source.avg_cost) / (v_target.qty + 1), 4)
       ELSE NULL
     END,
     'Repair return inspection', 'Approved for refurbished stock', v_group, auth.uid());
  UPDATE public.inventory_repair_returns
  SET inspection_status = 'approved', inspected_at = now(), inspected_by = auth.uid()
  WHERE id = p_return;
  RETURN jsonb_build_object('return_id', p_return, 'inspection_status', 'approved', 'idempotent', false);
END;
$function$;
ALTER FUNCTION public.set_repair_inventory_inspection(uuid, text, text)
  OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_repair_inventory_inspection(uuid, text, text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.set_repair_inventory_inspection(uuid, text, text)
  TO authenticated;
-- <<< END COMPONENT: Inventory 2.0 Foundation <<<


-- >>> BEGIN COMPONENT: Private helper caller hotfix (supabase/migrations/20261105021000_fix_inventory_private_helper_overload.sql) >>>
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
-- <<< END COMPONENT: Private helper caller hotfix <<<


-- >>> BEGIN COMPONENT: Inventory 2.0 bulk safety (supabase/migrations/20261116060000_inventory_2_bulk_safety.sql) >>>
-- REVIEW REQUIRED. Apply only after the Foundation and caller hotfix.
-- Verify the target project independently, back up, and stop inventory traffic.
-- Existing products are deliberately unclassified until an approved owner/admin
-- classifies them. No inventory quantity, cost, or movement is rewritten.

LOCK TABLE public.products, public.inventory_units, public.inventory,
  public.inventory_condition_balances, public.inventory_condition_movements,
  public.inventory_repair_returns IN SHARE ROW EXCLUSIVE MODE;

DO $preflight$
DECLARE
  item record;
  proc_row record;
BEGIN
  IF current_user <> 'postgres' THEN RAISE EXCEPTION 'Run as postgres'; END IF;
  IF current_setting('server_version_num')::integer < 170000 THEN
    RAISE EXCEPTION 'PostgreSQL 17 or newer is required';
  END IF;
  IF to_regclass('public.inventory_product_tracking') IS NOT NULL
     OR to_regprocedure('quote_studio_inventory_private.record_stock_movement_compat(uuid,text,integer,numeric,text,text)') IS NOT NULL
     OR to_regprocedure('quote_studio_inventory_private.require_bulk_product(uuid)') IS NOT NULL
     OR to_regprocedure('quote_studio_inventory_private.guard_serial_unit()') IS NOT NULL
     OR to_regprocedure('public.set_inventory_product_tracking(uuid,text)') IS NOT NULL THEN
    RAISE EXCEPTION 'Tracking objects already exist; inspect migration state';
  END IF;
  IF EXISTS (SELECT 1 FROM public.inventory_repair_returns WHERE inspection_status = 'pending') THEN
    RAISE EXCEPTION 'Resolve pending repair inspections before restricting deferred workflows';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM unnest(ARRAY[
      'public.inventory', 'public.stock_movements', 'public.inventory_condition_balances',
      'public.inventory_condition_movements', 'public.inventory_units',
      'public.inventory_repair_returns'
    ]) AS t(table_name)
    LEFT JOIN pg_class c ON c.oid = to_regclass(t.table_name)
    WHERE c.oid IS NULL OR c.relkind NOT IN ('r', 'p')
      OR c.relowner <> 'postgres'::regrole OR NOT c.relrowsecurity
  ) THEN
    RAISE EXCEPTION 'Inventory table ownership, type, or RLS differs from the reviewed Foundation';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM unnest(ARRAY[
      'public.inventory', 'public.stock_movements', 'public.inventory_condition_balances',
      'public.inventory_condition_movements', 'public.inventory_units',
      'public.inventory_repair_returns'
    ]) AS t(table_name)
    CROSS JOIN unnest(ARRAY['anon', 'authenticated', 'service_role']) AS r(role_name)
    CROSS JOIN unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) AS p(privilege)
    WHERE has_table_privilege(r.role_name, t.table_name, p.privilege)
  ) THEN
    RAISE EXCEPTION 'Application roles retain direct inventory write privileges';
  END IF;
  FOR item IN SELECT * FROM (VALUES
    ('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)',
     '4a14b766e85ee4bd1404df25dd1c8f2e5eab4228ce53ed888b695e8971268192', false, 3),
    ('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)',
     '91f1c14dd5b4307f48828608aa54826ad8747b5609c76583b0d01470aa3831bd', false, 4),
    ('quote_studio_inventory_private.apply_condition_movement(uuid,text,text,integer,numeric,text,text,text,uuid,uuid,uuid)',
     '7e2741d80679be350dc5929a9bd87b05764c77db3698707f4c74339b4ffadf13', false, 3),
    ('public.record_stock_movement(uuid,text,integer,numeric,text,text)',
     '18dc66cb2dad07bbdf7c2f9e6bb3f26536cf2546e312e91afd8375a05983f945', true, 3),
    ('public.submit_shift_report(uuid)',
     '1affe2e97ffb9c910bc6c74beb9d88b22fb6a56c2de156d5ead55ef3aa2cf843', true, 0),
    ('public.record_condition_stock_movement(uuid,text,text,integer,numeric,text,text,text)',
     '57c6891c49345dda1a88339f1025a30a111d4603ebbd202f4b9e1759b1906416', true, 4),
    ('public.record_condition_stock_issue(uuid,text,integer,text,text,text,uuid,uuid,text,text,text)',
     '6914de5346c27ad4b294ac0084491399af4b887696d0875bc125c55464391f4c', true, 8)
  ) AS expected(signature, digest, definer, default_count)
  LOOP
    SELECT p.*, l.lanname INTO proc_row FROM pg_proc p
      JOIN pg_language l ON l.oid = p.prolang
      WHERE p.oid = to_regprocedure(item.signature);
    IF NOT FOUND OR proc_row.proowner <> 'postgres'::regrole
       OR proc_row.prokind <> 'f' OR proc_row.lanname <> 'plpgsql'
       OR proc_row.prosecdef IS DISTINCT FROM item.definer
       OR proc_row.proconfig IS DISTINCT FROM ARRAY['search_path=""']::text[]
       OR proc_row.prorettype <> 'jsonb'::regtype
       OR proc_row.pronargdefaults <> item.default_count OR proc_row.proretset
       OR proc_row.proisstrict OR proc_row.proleakproof OR proc_row.provariadic <> 0
       OR proc_row.provolatile <> 'v' OR proc_row.proparallel <> 'u'
       OR encode(sha256(convert_to(replace(proc_row.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
          IS DISTINCT FROM item.digest THEN
      RAISE EXCEPTION 'Unexpected function definition: %', item.signature;
    END IF;
    IF NOT item.definer AND (
      EXISTS (SELECT 1 FROM aclexplode(coalesce(proc_row.proacl, acldefault('f', proc_row.proowner))) a
              WHERE a.grantee <> proc_row.proowner)
      OR has_function_privilege('authenticated', proc_row.oid, 'EXECUTE')
      OR has_function_privilege('anon', proc_row.oid, 'EXECUTE')
      OR has_function_privilege('service_role', proc_row.oid, 'EXECUTE')
    ) THEN
      RAISE EXCEPTION 'Unexpected private function privileges: %', item.signature;
    END IF;
    IF item.definer AND (
      EXISTS (SELECT 1 FROM aclexplode(coalesce(proc_row.proacl, acldefault('f', proc_row.proowner))) a
              WHERE a.grantee NOT IN (proc_row.proowner, 'authenticated'::regrole, 'service_role'::regrole)
                 OR (a.grantee <> proc_row.proowner AND a.is_grantable))
      OR has_function_privilege('anon', proc_row.oid, 'EXECUTE')
      OR NOT has_function_privilege('authenticated', proc_row.oid, 'EXECUTE')
    ) THEN
      RAISE EXCEPTION 'Unexpected public function privileges: %', item.signature;
    END IF;
  END LOOP;
  IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'quote_studio_inventory_private'
        AND p.proname = 'record_stock_movement') <> 2 THEN
    RAISE EXCEPTION 'Unexpected private record_stock_movement overloads';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_depend
    WHERE refclassid = 'pg_proc'::regclass
      AND refobjid = to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)')
      AND deptype = 'n'
  ) THEN
    RAISE EXCEPTION 'Registered dependencies on the six-argument helper require manual review';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
      AND p.oid NOT IN (
        to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'),
        to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)'),
        to_regprocedure('public.submit_shift_report(uuid)'),
        to_regprocedure('public.record_condition_stock_issue(uuid,text,integer,text,text,text,uuid,uuid,text,text,text)')
      )
      AND p.prosrc ~* 'quote_studio_inventory_private[[:space:]]*[.][[:space:]]*record_stock_movement[[:space:]]*[(]'
  ) THEN
    RAISE EXCEPTION 'Additional stored private-helper callers require manual review';
  END IF;
END;
$preflight$;

CREATE TABLE public.inventory_product_tracking (
  product_id uuid PRIMARY KEY REFERENCES public.products(id) ON DELETE RESTRICT,
  tracking_mode text NOT NULL CHECK (tracking_mode IN ('bulk', 'serialized')),
  classified_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  classified_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.inventory_product_tracking OWNER TO postgres;
ALTER TABLE public.inventory_product_tracking ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.inventory_product_tracking FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.inventory_product_tracking TO authenticated;
CREATE POLICY inventory_product_tracking_approved_read ON public.inventory_product_tracking
  FOR SELECT TO authenticated USING (quote_studio_account_private.is_account_approved());

CREATE FUNCTION public.set_inventory_product_tracking(p_product uuid, p_mode text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  IF auth.uid() IS NULL OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Owner or admin permission required' USING ERRCODE = '42501';
  END IF;
  IF p_mode IS NULL OR p_mode NOT IN ('bulk', 'serialized') THEN
    RAISE EXCEPTION 'Invalid tracking mode' USING ERRCODE = '22023';
  END IF;
  PERFORM 1 FROM public.products WHERE id = p_product AND active = true FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found or inactive' USING ERRCODE = '23503'; END IF;
  IF p_mode = 'bulk' AND EXISTS (
    SELECT 1 FROM public.inventory_units WHERE product_id = p_product AND serial_number IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Product has serialized units and cannot be classified as bulk' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.inventory_product_tracking(product_id, tracking_mode, classified_by, classified_at)
  VALUES (p_product, p_mode, auth.uid(), now())
  ON CONFLICT (product_id) DO UPDATE SET tracking_mode = EXCLUDED.tracking_mode,
    classified_by = EXCLUDED.classified_by, classified_at = EXCLUDED.classified_at;
END;
$function$;
ALTER FUNCTION public.set_inventory_product_tracking(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_inventory_product_tracking(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_inventory_product_tracking(uuid, text) TO authenticated;

CREATE FUNCTION quote_studio_inventory_private.require_bulk_product(p_product uuid)
RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $function$
BEGIN
  PERFORM 1 FROM public.products WHERE id = p_product AND active = true FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found or inactive' USING ERRCODE = '23503'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.inventory_product_tracking
    WHERE product_id = p_product AND tracking_mode = 'bulk'
  ) THEN
    RAISE EXCEPTION 'Product must be classified as bulk before stock movement' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.inventory_units WHERE product_id = p_product AND serial_number IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Bulk stock movement forbidden for product with serialized units' USING ERRCODE = '22023';
  END IF;
END;
$function$;
ALTER FUNCTION quote_studio_inventory_private.require_bulk_product(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION quote_studio_inventory_private.require_bulk_product(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION quote_studio_inventory_private.guard_serial_unit()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  IF NEW.serial_number IS NOT NULL THEN
    PERFORM 1 FROM public.products WHERE id = NEW.product_id FOR UPDATE;
    IF NOT FOUND OR NOT EXISTS (
      SELECT 1 FROM public.inventory_product_tracking
      WHERE product_id = NEW.product_id AND tracking_mode = 'serialized'
    ) THEN
      RAISE EXCEPTION 'Product must be classified as serialized before adding a serial number' USING ERRCODE = '22023';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;
ALTER FUNCTION quote_studio_inventory_private.guard_serial_unit() OWNER TO postgres;
REVOKE ALL ON FUNCTION quote_studio_inventory_private.guard_serial_unit()
  FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER inventory_units_serial_tracking_guard
  BEFORE INSERT OR UPDATE OF product_id, serial_number ON public.inventory_units
  FOR EACH ROW EXECUTE FUNCTION quote_studio_inventory_private.guard_serial_unit();

-- Renaming preserves the six-argument function OID and body. Calls using the
-- old name now resolve unambiguously to the seven-argument helper.
ALTER FUNCTION quote_studio_inventory_private.record_stock_movement(uuid, text, integer, numeric, text, text)
  RENAME TO record_stock_movement_compat;

DO $patch$
DECLARE
  item record;
  definition text;
  replacement text;
  marker text;
  modified text;
BEGIN
  FOR item IN SELECT * FROM (VALUES
    ('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)',
     '  IF auth.uid() IS NULL THEN RAISE EXCEPTION ''Login required''; END IF;',
     E'\n  PERFORM quote_studio_inventory_private.require_bulk_product(p_product);'),
    ('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)',
     E'  WHERE product_id = p_product AND condition = ''legacy_unclassified''\n  FOR UPDATE;',
     E'\n  IF v_balance.qty IS DISTINCT FROM v_stock.qty OR\n     (v_balance.qty > 0 AND v_balance.cost_status = ''verified'' AND v_balance.avg_cost IS DISTINCT FROM v_stock.avg_cost) THEN\n    RAISE EXCEPTION ''Legacy inventory requires reconciliation before stock movement'' USING ERRCODE = ''22023'';\n  END IF;'),
    ('quote_studio_inventory_private.apply_condition_movement(uuid,text,text,integer,numeric,text,text,text,uuid,uuid,uuid)',
     '  IF auth.uid() IS NULL THEN RAISE EXCEPTION ''Login required'' USING ERRCODE = ''42501''; END IF;',
     E'\n  IF p_condition NOT IN (''new'', ''refurbished'', ''legacy_unclassified'') OR p_movement_type = ''repair_return'' THEN\n    RAISE EXCEPTION ''Deferred inventory workflow is disabled'' USING ERRCODE = ''42501'';\n  END IF;\n  PERFORM quote_studio_inventory_private.require_bulk_product(p_product);')
  ) AS targets(signature, anchor, addition)
  LOOP
    definition := replace(
      pg_get_functiondef(to_regprocedure(item.signature)), E'\r\n', E'\n'
    );
    marker := item.anchor;
    IF (length(definition) - length(replace(definition, marker, ''))) <> length(marker) THEN
      RAISE EXCEPTION 'Unexpected helper patch anchor: %', item.signature;
    END IF;
    replacement := marker || item.addition;
    modified := replace(definition, marker, replacement);
    EXECUTE modified;
    IF position(item.addition IN replace(
      pg_get_functiondef(to_regprocedure(item.signature)), E'\r\n', E'\n'
    )) = 0 THEN
      RAISE EXCEPTION 'Helper patch verification failed: %', item.signature;
    END IF;
  END LOOP;
END;
$patch$;

DO $deferred$
DECLARE
  signature text;
  routine oid;
  owner_oid oid := 'postgres'::regrole;
BEGIN
  FOREACH signature IN ARRAY ARRAY[
    'public.record_serialized_condition_receipt(uuid,text,text,numeric,text,text)',
    'public.record_serialized_condition_issue(uuid,text,text,text,uuid,uuid,text,text,text)',
    'public.transfer_condition_stock(uuid,text,text,integer,text,text)',
    'public.receive_repair_inventory(uuid)',
    'public.set_repair_inventory_inspection(uuid,text,text)'
  ] LOOP
    routine := to_regprocedure(signature);
    IF routine IS NULL OR NOT EXISTS (
      SELECT 1 FROM pg_proc WHERE oid = routine AND proowner = owner_oid
        AND prokind = 'f' AND prosecdef AND proconfig = ARRAY['search_path=""']::text[]
    ) OR EXISTS (
      SELECT 1 FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
      WHERE p.oid = routine AND a.grantee NOT IN (0, owner_oid, 'anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole)
    ) THEN RAISE EXCEPTION 'Unexpected deferred function or grant: %', signature; END IF;
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role', routine::regprocedure);
    IF has_function_privilege('anon', routine, 'EXECUTE')
       OR has_function_privilege('authenticated', routine, 'EXECUTE')
       OR has_function_privilege('service_role', routine, 'EXECUTE') THEN
      RAISE EXCEPTION 'Deferred function remains executable through role membership: %', signature;
    END IF;
  END LOOP;
END;
$deferred$;

DO $postflight$
DECLARE
  routine oid;
BEGIN
  IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'quote_studio_inventory_private'
        AND p.proname = 'record_stock_movement') <> 1
     OR to_regprocedure('quote_studio_inventory_private.record_stock_movement_compat(uuid,text,integer,numeric,text,text)') IS NULL
     OR NOT has_function_privilege('authenticated', 'public.record_condition_stock_movement(uuid,text,text,integer,numeric,text,text,text)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.record_condition_stock_issue(uuid,text,integer,text,text,text,uuid,uuid,text,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Inventory safety postflight failed';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_class c,
      LATERAL aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a
    WHERE c.oid = 'public.inventory_product_tracking'::regclass
      AND (a.grantee NOT IN ('postgres'::regrole, 'authenticated'::regrole)
        OR (a.grantee = 'authenticated'::regrole AND
            (a.privilege_type <> 'SELECT' OR a.is_grantable)))
  ) OR EXISTS (
    SELECT 1 FROM unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN']) privilege
    CROSS JOIN unnest(ARRAY['anon', 'authenticated', 'service_role']) role_name
    WHERE has_table_privilege(role_name, 'public.inventory_product_tracking', privilege)
  ) OR NOT has_table_privilege('authenticated', 'public.inventory_product_tracking', 'SELECT')
    OR has_table_privilege('anon', 'public.inventory_product_tracking', 'SELECT')
    OR has_table_privilege('service_role', 'public.inventory_product_tracking', 'SELECT') THEN
    RAISE EXCEPTION 'Unexpected tracking table privileges';
  END IF;
  routine := 'public.set_inventory_product_tracking(uuid,text)'::regprocedure;
  IF EXISTS (
    SELECT 1 FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    WHERE p.oid = routine
      AND (a.grantee NOT IN (p.proowner, 'authenticated'::regrole)
           OR (a.grantee <> p.proowner AND a.is_grantable))
  ) OR NOT has_function_privilege('authenticated', routine, 'EXECUTE')
    OR has_function_privilege('anon', routine, 'EXECUTE')
    OR has_function_privilege('service_role', routine, 'EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected classification function privileges';
  END IF;
  FOREACH routine IN ARRAY ARRAY[
    'quote_studio_inventory_private.require_bulk_product(uuid)'::regprocedure::oid,
    'quote_studio_inventory_private.guard_serial_unit()'::regprocedure::oid
  ] LOOP
    IF EXISTS (
      SELECT 1 FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
      WHERE p.oid = routine AND a.grantee <> p.proowner
    ) OR has_function_privilege('anon', routine, 'EXECUTE')
      OR has_function_privilege('authenticated', routine, 'EXECUTE')
      OR has_function_privilege('service_role', routine, 'EXECUTE') THEN
      RAISE EXCEPTION 'Unexpected private safeguard privileges: %', routine::regprocedure;
    END IF;
  END LOOP;
END;
$postflight$;
-- <<< END COMPONENT: Inventory 2.0 bulk safety <<<


-- Final in-transaction assertions: canonical callers, helper resolution,
-- security properties, and direct/effective EXECUTE restrictions.
DO $inventory_2_atomic_postflight$
DECLARE
  stock oid := pg_catalog.to_regprocedure(
    'public.record_stock_movement(uuid,text,integer,numeric,text,text)'
  );
  shift_submit oid := pg_catalog.to_regprocedure('public.submit_shift_report(uuid)');
  active_helper oid := pg_catalog.to_regprocedure(
    'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)'
  );
  legacy_helper oid := pg_catalog.to_regprocedure(
    'quote_studio_inventory_private.record_stock_movement_compat(uuid,text,integer,numeric,text,text)'
  );
BEGIN
  IF stock IS NULL OR shift_submit IS NULL OR active_helper IS NULL OR legacy_helper IS NULL
     OR pg_catalog.to_regprocedure(
       'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
     ) IS NOT NULL
     OR (SELECT count(*) FROM pg_catalog.pg_proc p
         JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'quote_studio_inventory_private'
           AND p.proname = 'record_stock_movement') <> 1 THEN
    RAISE EXCEPTION 'Final helper overload resolution is not unambiguous';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = stock AND p.proowner = 'postgres'::regrole
      AND p.prokind = 'f' AND p.prosecdef AND p.provolatile = 'v'
      AND p.proparallel = 'u' AND p.pronargdefaults = 3
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = '18dc66cb2dad07bbdf7c2f9e6bb3f26536cf2546e312e91afd8375a05983f945'
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a
        WHERE a.grantee NOT IN (
          p.proowner, 'authenticated'::regrole, 'service_role'::regrole
        ) OR a.privilege_type <> 'EXECUTE' OR a.is_grantable
      )
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = shift_submit AND p.proowner = 'postgres'::regrole
      AND p.prokind = 'f' AND p.prosecdef AND p.provolatile = 'v'
      AND p.proparallel = 'u' AND p.pronargdefaults = 0
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = '1affe2e97ffb9c910bc6c74beb9d88b22fb6a56c2de156d5ead55ef3aa2cf843'
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a
        WHERE a.grantee NOT IN (
          p.proowner, 'authenticated'::regrole, 'service_role'::regrole
        ) OR a.privilege_type <> 'EXECUTE' OR a.is_grantable
      )
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
  ) THEN
    RAISE EXCEPTION 'Final public caller fingerprints, security, or grants differ';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = active_helper AND p.proowner = 'postgres'::regrole
      AND p.prokind = 'f' AND NOT p.prosecdef
      AND p.provolatile = 'v' AND p.proparallel = 'u'
      AND p.pronargdefaults = 4
      AND p.proargnames = ARRAY[
        'p_product','p_type','p_quantity','p_cost','p_reference','p_notes','p_destination_id'
      ]::text[]
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = 'f977611cff1215f59060c480c76683472440a0aabee0a560c86b7c3857a4ebc9'
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a WHERE a.grantee <> p.proowner
      )
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = legacy_helper AND p.proowner = 'postgres'::regrole
      AND p.pronargdefaults = 3
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = '3bf360ace1cd1e3369543862bdf6df2e1fbbcfe1ca2400c97af89962ac8b5402'
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a WHERE a.grantee <> p.proowner
      )
  ) THEN
    RAISE EXCEPTION 'Final private helper fingerprints, security, or grants differ';
  END IF;
END;
$inventory_2_atomic_postflight$;

COMMIT;
