-- REVIEW REQUIRED. Apply only after the Foundation and caller hotfix.
-- Verify the target project independently, back up, and stop inventory traffic.
-- Existing products are deliberately unclassified until an approved owner/admin
-- classifies them. No inventory quantity, cost, or movement is rewritten.
BEGIN;
SET LOCAL search_path = pg_catalog, pg_temp;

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
COMMIT;
