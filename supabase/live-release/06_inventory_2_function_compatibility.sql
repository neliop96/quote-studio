-- LIVE-specific Inventory 2.0 compatibility bridge.
-- Source snapshot: LIVE_function_inspection.txt (2026-11-20).
-- This file is a component of 07_inventory_2_atomic_deploy.sql, not a
-- separately executable deployment step. Do not execute it by itself.
-- The wrapper functions here call the six-argument helper; Foundation replaces
-- that helper and adds the seven-argument overload, then the unchanged caller
-- hotfix patches both callers to pass explicit NULL::uuid before commit.
BEGIN;
SET LOCAL search_path = pg_catalog, pg_temp;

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

COMMIT;
