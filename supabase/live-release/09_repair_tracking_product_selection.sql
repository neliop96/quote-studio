-- LIVE-specific Repair Tracking Phase 2: product selection and immutable snapshots.
-- Target: LIVE fssyblwhkqfarpbjujsb; verify the SQL Editor project independently.
-- Adapted from the STAGING migration; creates no inventory or stock rows.
-- Requires live-release/08_repair_tracking_phase1.sql to have committed.
BEGIN;
SET LOCAL search_path = pg_catalog, pg_temp;

LOCK TABLE public.products, public.device_repairs IN SHARE ROW EXCLUSIVE MODE;

DO $preflight$
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run this migration as postgres' USING ERRCODE = '42501';
  END IF;
  IF current_setting('server_version_num')::integer < 170000 THEN
    RAISE EXCEPTION 'PostgreSQL 17 or newer is required';
  END IF;
  IF to_regrole('postgres') IS NULL OR to_regrole('anon') IS NULL
     OR to_regrole('authenticated') IS NULL OR to_regrole('service_role') IS NULL THEN
    RAISE EXCEPTION 'Required Supabase database roles are missing';
  END IF;
  IF to_regclass('public.products') IS NULL
     OR to_regclass('public.device_repairs') IS NULL
     OR to_regprocedure('public.device_repairs_guard()') IS NULL
     OR to_regprocedure('public.is_admin()') IS NULL
     OR to_regprocedure('quote_studio_account_private.is_account_approved()') IS NULL THEN
    RAISE EXCEPTION 'Repair Tracking Phase 1 and account approval must be installed first';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    WHERE c.oid = 'public.products'::regclass
      AND c.relkind IN ('r', 'p')
      AND c.relowner = 'postgres'::regrole AND c.relrowsecurity
      AND NOT c.relforcerowsecurity
  ) OR EXISTS (
    SELECT 1
    FROM (VALUES
      ('part', 'text'),
      ('category', 'text'),
      ('subcategory', 'text'),
      ('description', 'text'),
      ('active', 'boolean')
    ) expected(column_name, data_type)
    LEFT JOIN information_schema.columns actual
      ON actual.table_schema = 'public' AND actual.table_name = 'products'
     AND actual.column_name = expected.column_name
    WHERE actual.column_name IS NULL OR actual.data_type <> expected.data_type
  ) THEN
    RAISE EXCEPTION 'LIVE products ownership, RLS, or required columns differ from the reviewed schema';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_trigger t
    WHERE t.tgrelid = 'public.products'::regclass
      AND NOT t.tgisinternal AND t.tgenabled <> 'D'
  ) THEN
    RAISE EXCEPTION 'Unexpected enabled products trigger may add unreviewed SECURITY DEFINER side effects';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure('public.device_repairs_guard()')
      AND p.proowner = 'postgres'::regrole AND p.prosecdef
      AND p.provolatile = 'v' AND p.proparallel = 'u'
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND p.pronargdefaults = 0
      AND p.prorettype = 'trigger'::regtype
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = '274c9bbd895670b10493e6b99a1278bd75492c8022450af3c2ad5b382b8812f6'
      AND NOT pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a WHERE a.grantee <> p.proowner
      )
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    WHERE c.oid = 'public.device_repairs'::regclass
      AND c.relkind = 'r' AND c.relowner = 'postgres'::regrole
      AND c.relrowsecurity AND NOT c.relforcerowsecurity
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_trigger t
    WHERE t.tgrelid = 'public.device_repairs'::regclass
      AND t.tgfoid = 'public.device_repairs_guard()'::regprocedure
      AND t.tgname = 'device_repairs_guard' AND NOT t.tgisinternal
      AND t.tgenabled = 'O'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_policy p
    WHERE p.polrelid = 'public.device_repairs'::regclass
      AND p.polname = 'device_repairs_approved_account_gate'
      AND NOT p.polpermissive AND p.polcmd = '*'
      AND pg_catalog.pg_get_expr(p.polqual, p.polrelid) ILIKE '%is_account_approved%'
      AND pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid) ILIKE '%is_account_approved%'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure('public.is_admin()')
      AND p.proowner = 'postgres'::regrole AND p.prosecdef
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
  ) THEN
    RAISE EXCEPTION 'LIVE Phase 1 guard, approval policy, or administrator authorization differs from reviewed definitions';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure('quote_studio_account_private.is_account_approved()')
      AND p.proowner = 'postgres'::regrole AND p.prosecdef
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure('quote_studio_account_private.require_account_approved()')
      AND p.proowner = 'postgres'::regrole AND p.prosecdef
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.has_function_privilege('postgres', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
      AND p.prosrc ILIKE '%is_account_approved%'
  ) THEN
    RAISE EXCEPTION 'LIVE account-approval helper security or grants changed after Phase 1';
  END IF;
  IF EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'products' AND column_name = 'manufacturer')
     OR EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'device_repairs'
         AND column_name IN ('product_id', 'product_description', 'product_category', 'product_subcategory'))
     OR to_regprocedure('public.create_product_for_repair(text,text,text,text,text)') IS NOT NULL
     OR to_regclass('public.products_part_normalized_key') IS NOT NULL THEN
    RAISE EXCEPTION 'Product selection objects already exist; inspect before applying';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.products GROUP BY lower(btrim(part)) HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Existing products have duplicate part numbers after trimming and case folding; resolve manually first';
  END IF;
END;
$preflight$;

-- Products: manufacturer is distinct from supplier. Existing rows stay NULL.
ALTER TABLE public.products
  ADD COLUMN manufacturer text
  CONSTRAINT products_manufacturer_length
    CHECK (manufacturer IS NULL OR length(btrim(manufacturer)) BETWEEN 1 AND 160);
CREATE UNIQUE INDEX products_part_normalized_key
  ON public.products (lower(btrim(part)));

-- Repairs: optional product link plus a historical snapshot. The snapshot columns are
-- filled by the guard trigger from the product at insert time and are never client-writable.
ALTER TABLE public.device_repairs
  ADD COLUMN product_id uuid REFERENCES public.products(id) ON DELETE SET NULL,
  ADD COLUMN product_description text,
  ADD COLUMN product_category text,
  ADD COLUMN product_subcategory text;
CREATE INDEX device_repairs_product_id_idx
  ON public.device_repairs(product_id) WHERE product_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.device_repairs_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  actor_id uuid := auth.uid();
  actor_role text;
  chosen public.products%ROWTYPE;
BEGIN
  PERFORM quote_studio_account_private.require_account_approved();

  IF actor_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;

  SELECT profile.role INTO actor_role
  FROM public.profiles AS profile
  WHERE profile.id = actor_id
    AND profile.role IN ('owner', 'admin', 'manager', 'supervisor', 'user', 'employee');
  IF actor_role IS NULL THEN
    RAISE EXCEPTION 'Repair tracking edit permission required' USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.status IS DISTINCT FROM 'sent' THEN
      RAISE EXCEPTION 'A new repair must start in sent status' USING ERRCODE = '23514';
    END IF;
    NEW.device_category := lower(trim(NEW.device_category));
    NEW.repair_number :=
      'REP-' || lpad(nextval('public.device_repairs_repair_number_seq')::text, 8, '0');
    NEW.created_by := actor_id;
    NEW.updated_by := actor_id;
    NEW.created_at := statement_timestamp();
    NEW.updated_at := NEW.created_at;

    NEW.product_description := NULL;
    NEW.product_category := NULL;
    NEW.product_subcategory := NULL;
    IF NEW.product_id IS NOT NULL THEN
      SELECT * INTO chosen FROM public.products WHERE id = NEW.product_id AND active = true;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Selected product was not found or is inactive' USING ERRCODE = '23503';
      END IF;
      NEW.product_description := chosen.description;
      NEW.product_category := chosen.category;
      NEW.product_subcategory := chosen.subcategory;
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.repair_number IS DISTINCT FROM OLD.repair_number
     OR NEW.date_sent IS DISTINCT FROM OLD.date_sent
     OR NEW.created_by IS DISTINCT FROM OLD.created_by
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Repair identity, sent date, and creation metadata are immutable'
      USING ERRCODE = '42501';
  END IF;

  -- The product link may only be cleared by the foreign key when a product is deleted.
  IF (NEW.product_id IS DISTINCT FROM OLD.product_id AND NEW.product_id IS NOT NULL)
     OR NEW.product_description IS DISTINCT FROM OLD.product_description
     OR NEW.product_category IS DISTINCT FROM OLD.product_category
     OR NEW.product_subcategory IS DISTINCT FROM OLD.product_subcategory THEN
    RAISE EXCEPTION 'Product snapshot is immutable' USING ERRCODE = '42501';
  END IF;

  IF OLD.status IN ('received', 'returned_unrepaired', 'beyond_repair', 'cancelled')
     AND NEW.status IS DISTINCT FROM OLD.status THEN
    RAISE EXCEPTION 'Closed repairs cannot be reopened or moved to another status'
      USING ERRCODE = '23514';
  END IF;
  IF OLD.status = 'sent'
     AND NEW.status NOT IN (
       'sent', 'in_repair', 'received', 'returned_unrepaired', 'beyond_repair', 'cancelled'
     ) THEN
    RAISE EXCEPTION 'Invalid repair status transition' USING ERRCODE = '23514';
  END IF;
  IF OLD.status = 'in_repair'
     AND NEW.status NOT IN (
       'in_repair', 'received', 'returned_unrepaired', 'beyond_repair', 'cancelled'
     ) THEN
    RAISE EXCEPTION 'Invalid repair status transition' USING ERRCODE = '23514';
  END IF;

  NEW.device_category := lower(trim(NEW.device_category));
  NEW.updated_by := actor_id;
  NEW.updated_at := statement_timestamp();
  RETURN NEW;
END;
$function$;
ALTER FUNCTION public.device_repairs_guard() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.device_repairs_guard()
  FROM PUBLIC, anon, authenticated, service_role;

-- Only product_id is client-insertable; snapshot columns are trigger-populated.
GRANT INSERT (product_id) ON TABLE public.device_repairs TO authenticated;

CREATE FUNCTION public.create_product_for_repair(
  p_part text,
  p_category text,
  p_subcategory text,
  p_manufacturer text,
  p_description text
)
RETURNS public.products
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  actor_id uuid := auth.uid();
  part_value text := btrim(coalesce(p_part, ''));
  category_value text := btrim(coalesce(p_category, ''));
  subcategory_value text := btrim(coalesce(p_subcategory, ''));
  manufacturer_value text := nullif(btrim(coalesce(p_manufacturer, '')), '');
  description_value text := btrim(coalesce(p_description, ''));
  created public.products%ROWTYPE;
BEGIN
  IF actor_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  IF NOT quote_studio_account_private.is_account_approved() THEN
    RAISE EXCEPTION 'Approved account required' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles AS profile
    WHERE profile.id = actor_id
      AND profile.role IN ('owner', 'admin', 'manager', 'supervisor', 'user', 'employee')
  ) THEN
    RAISE EXCEPTION 'Repair tracking edit permission required' USING ERRCODE = '42501';
  END IF;

  IF length(part_value) NOT BETWEEN 1 AND 160 THEN
    RAISE EXCEPTION 'Part number is required (160 characters maximum)' USING ERRCODE = '22023';
  END IF;
  IF length(category_value) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Category is required (120 characters maximum)' USING ERRCODE = '22023';
  END IF;
  IF length(subcategory_value) > 120 THEN
    RAISE EXCEPTION 'Subcategory is limited to 120 characters' USING ERRCODE = '22023';
  END IF;
  IF length(description_value) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Description is required (500 characters maximum)' USING ERRCODE = '22023';
  END IF;
  IF manufacturer_value IS NOT NULL AND length(manufacturer_value) > 160 THEN
    RAISE EXCEPTION 'Manufacturer is limited to 160 characters' USING ERRCODE = '22023';
  END IF;

  -- Price keeps its default of 0, an unknown-price placeholder rather than a verified cost.
  BEGIN
    INSERT INTO public.products (part, category, subcategory, description, manufacturer)
    VALUES (part_value, category_value, subcategory_value, description_value, manufacturer_value)
    RETURNING * INTO created;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'A product with this part number already exists (it may be archived)' USING ERRCODE = '23505';
  END;
  RETURN created;
END;
$function$;
ALTER FUNCTION public.create_product_for_repair(text, text, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_product_for_repair(text, text, text, text, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_product_for_repair(text, text, text, text, text)
  TO authenticated;

DO $postconditions$
BEGIN
  IF has_function_privilege('anon', 'public.create_product_for_repair(text,text,text,text,text)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.create_product_for_repair(text,text,text,text,text)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.create_product_for_repair(text,text,text,text,text)', 'EXECUTE')
     OR EXISTS (
       SELECT 1
       FROM pg_catalog.pg_proc p
       CROSS JOIN LATERAL pg_catalog.aclexplode(
         coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
       ) a
       WHERE p.oid = 'public.create_product_for_repair(text,text,text,text,text)'::regprocedure
         AND a.grantee = 0 AND a.privilege_type = 'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'create_product_for_repair EXECUTE grants are unsafe';
  END IF;
  IF has_column_privilege('authenticated', 'public.device_repairs', 'product_description', 'INSERT')
     OR has_column_privilege('authenticated', 'public.device_repairs', 'product_category', 'INSERT')
     OR has_column_privilege('authenticated', 'public.device_repairs', 'product_subcategory', 'INSERT')
     OR has_column_privilege('authenticated', 'public.device_repairs', 'product_id', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.device_repairs', 'product_description', 'UPDATE')
     OR NOT has_column_privilege('authenticated', 'public.device_repairs', 'product_id', 'INSERT') THEN
    RAISE EXCEPTION 'Repair product snapshot grants are unsafe';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = 'public.device_repairs_guard()'::regprocedure
      AND p.proowner = 'postgres'::regrole AND p.prosecdef
      AND p.provolatile = 'v' AND p.proparallel = 'u'
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = '3855570ed044812f3d724daef607dc732d807bc43b281c8160cf138bbc2ffcbc'
      AND pg_catalog.has_function_privilege('postgres', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
  ) THEN
    RAISE EXCEPTION 'LIVE Phase 2 repair guard body or security properties differ';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_trigger t
    WHERE t.tgrelid = 'public.device_repairs'::regclass
      AND t.tgfoid = 'public.device_repairs_guard()'::regprocedure
      AND t.tgname = 'device_repairs_guard'
      AND NOT t.tgisinternal AND t.tgenabled = 'O'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_policy p
    WHERE p.polrelid = 'public.device_repairs'::regclass
      AND p.polname = 'device_repairs_approved_account_gate'
      AND NOT p.polpermissive AND p.polcmd = '*'
      AND pg_catalog.pg_get_expr(p.polqual, p.polrelid) ILIKE '%is_account_approved%'
      AND pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid) ILIKE '%is_account_approved%'
  ) THEN
    RAISE EXCEPTION 'LIVE Phase 2 changed or disabled repair approval enforcement';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure('public.create_product_for_repair(text,text,text,text,text)')
      AND p.proowner = 'postgres'::regrole AND p.prosecdef
      AND p.provolatile = 'v' AND p.proparallel = 'u'
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND p.pronargdefaults = 0
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex')
        = 'b0e7ab6394552be3f478d63439bb4769fc79a824e795b7bc5fad10ab8413eca4'
      AND p.prosrc ILIKE '%is_account_approved%'
      AND p.prosrc ILIKE '%role IN%'
      AND p.prosrc NOT ILIKE '%inventory%'
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE'
      )
  ) THEN
    RAISE EXCEPTION 'Repair product RPC approval, role, or privilege checks differ';
  END IF;
END;
$postconditions$;

COMMENT ON COLUMN public.products.manufacturer IS
  'Manufacturer of the part; distinct from supplier. NULL when unknown.';
COMMENT ON FUNCTION public.create_product_for_repair(text, text, text, text, text) IS
  'Creates a product from Repair Tracking for operational roles. Price stays at the default 0 placeholder; no inventory or stock movement rows are created.';
COMMENT ON COLUMN public.device_repairs.product_description IS
  'Historical snapshot of the selected product at registration time; never updated when products change.';

COMMIT;
