-- Repair Tracking product selection: manufacturer on products, product snapshot on repairs,
-- case-insensitive part uniqueness, and a narrow product-creation RPC.
-- STAGING ONLY: target project bzejwackkozoqqrxfnrz after separate approval.
-- Requires 20261104020000_repair_tracking_phase1.sql. Creates no inventory or stock rows.
BEGIN;

DO $preflight$
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run this migration as postgres' USING ERRCODE = '42501';
  END IF;
  IF to_regclass('public.products') IS NULL
     OR to_regclass('public.device_repairs') IS NULL
     OR to_regprocedure('public.device_repairs_guard()') IS NULL
     OR to_regprocedure('public.is_admin()') IS NULL
     OR to_regprocedure('quote_studio_account_private.is_account_approved()') IS NULL THEN
    RAISE EXCEPTION 'Repair Tracking Phase 1 and account approval must be installed first';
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
     OR has_function_privilege('public', 'public.create_product_for_repair(text,text,text,text,text)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.create_product_for_repair(text,text,text,text,text)', 'EXECUTE') THEN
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
    SELECT 1 FROM pg_proc
    WHERE oid = 'public.device_repairs_guard()'::regprocedure AND prosecdef
  ) THEN
    RAISE EXCEPTION 'Repair guard must remain SECURITY DEFINER';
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
