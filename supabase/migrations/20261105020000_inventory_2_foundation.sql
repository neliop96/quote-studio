-- Inventory 2.0 additive foundation.
-- STAGING ONLY: prepare for separate review and approval before application.
-- Requires the audited inventory, account-approval, projects, and Repair Tracking
-- migrations. Existing inventory remains legacy_unclassified; it is never
-- silently classified as new.
BEGIN;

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

COMMIT;
