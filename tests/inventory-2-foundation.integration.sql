\set ON_ERROR_STOP on
\set QUIET on

-- Run only against an isolated local Supabase database after the foundation
-- migration has been reviewed and applied locally. All fixtures roll back.
\set product_id 'b5d7a2a4-6cb2-4c5f-9f4d-6dca3f034d31'
\set customer_id 'c6e8b3b5-7dc3-4d60-a05e-7edb4f145e42'
\set project_id 'd7f9c4c6-8ed4-4e71-b16f-8fec50256f53'
\set repair_id 'e8a0d5d7-9fe5-4f82-c270-90fd61367064'
\set shift_report_id 'f9b1e6e8-a0f6-4083-d381-a1e072d78175'
\set serialized_unit_id 'a0c2f7f9-b107-4194-e492-b2f183e89286'
\set approved_owner_id '00000000-0000-0000-0000-000000000001'
\set approved_manager_id '00000000-0000-0000-0000-000000000002'
\set approved_employee_id '00000000-0000-0000-0000-000000000003'
\set unapproved_employee_id '00000000-0000-0000-0000-000000000004'

BEGIN;

DO $preflight$
DECLARE
  required_name text;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Inventory foundation checks must run as local postgres';
  END IF;
  FOREACH required_name IN ARRAY ARRAY[
    'public.inventory_condition_balances',
    'public.inventory_condition_movements',
    'public.inventory_repair_returns',
    'public.inventory_units',
    'public.inventory_installations',
    'public.inventory_issue_destinations'
  ] LOOP
    IF to_regclass(required_name) IS NULL THEN
      RAISE EXCEPTION 'Missing Inventory 2.0 object: %', required_name;
    END IF;
  END LOOP;
END;
$preflight$;

SELECT set_config('request.jwt.claim.sub', :'approved_owner_id', true);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'approved_owner_id', 'role', 'authenticated')::text,
  true
);

INSERT INTO public.products(id, part, category, subcategory, description, price, active)
VALUES (:'product_id', 'INV2-FOUNDATION', 'Test', 'Inventory', 'Inventory 2.0 fixture', 0, true);
INSERT INTO public.customers(id, name) VALUES (:'customer_id', 'Inventory 2.0 Fixture Customer');
INSERT INTO public.projects(id, name, items, created_by)
VALUES (
  :'project_id', 'Inventory 2.0 Fixture Project',
  jsonb_build_array(jsonb_build_object('product_id', :'product_id', 'qty', 1)),
  :'approved_owner_id'
);

-- Legacy receipt and issue remain available through the existing RPC and are
-- mirrored into the authoritative legacy_unclassified balance.
SELECT public.record_stock_movement(
  :'product_id'::uuid, 'receive', 5, 10, 'TEST-LEGACY-RECEIVE', 'legacy receipt'
);
SELECT public.record_stock_movement(
  :'product_id'::uuid, 'issue', 2, NULL, 'TEST-LEGACY-ISSUE', 'legacy issue'
);
DO $legacy$
BEGIN
  IF (SELECT qty FROM public.inventory WHERE product_id = :'product_id'::uuid) <> 3
     OR (SELECT qty FROM public.inventory_condition_balances
         WHERE product_id = :'product_id'::uuid AND condition = 'legacy_unclassified') <> 3
     OR (SELECT count(*) FROM public.inventory_condition_movements
         WHERE product_id = :'product_id'::uuid AND condition = 'legacy_unclassified') <> 2 THEN
    RAISE EXCEPTION 'Legacy receipt/issue compatibility failed';
  END IF;
END;
$legacy$;

-- New-condition weighted average and issue.
SELECT public.record_condition_stock_movement(
  :'product_id'::uuid, 'new', 'receive', 10, 20, 'verified',
  'TEST-NEW-RECEIVE', 'new stock'
);
SELECT public.record_condition_stock_issue(
  :'product_id'::uuid, 'new', 3, 'TEST-NEW-ISSUE', 'new issue',
  'customer', :'customer_id'::uuid, NULL, NULL, NULL, NULL
);
DO $new_stock$
BEGIN
  IF (SELECT qty FROM public.inventory_condition_balances
      WHERE product_id = :'product_id'::uuid AND condition = 'new') <> 7
     OR (SELECT avg_cost FROM public.inventory_condition_balances
         WHERE product_id = :'product_id'::uuid AND condition = 'new') <> 20
     OR (SELECT count(*) FROM public.inventory_issue_destinations
         WHERE destination_type = 'customer') <> 1 THEN
    RAISE EXCEPTION 'New-condition receipt/issue or destination failed';
  END IF;
END;
$new_stock$;

-- Condition transfer preserves quantity and verified cost.
SELECT public.transfer_condition_stock(
  :'product_id'::uuid, 'new', 'refurbished', 2,
  'TEST-TRANSFER', 'approved condition transfer'
);
DO $transfer$
BEGIN
  IF (SELECT qty FROM public.inventory_condition_balances
      WHERE product_id = :'product_id'::uuid AND condition = 'new') <> 5
     OR (SELECT qty FROM public.inventory_condition_balances
         WHERE product_id = :'product_id'::uuid AND condition = 'refurbished') <> 2
     OR (SELECT avg_cost FROM public.inventory_condition_balances
         WHERE product_id = :'product_id'::uuid AND condition = 'refurbished') <> 20
     OR (SELECT count(*) FROM public.inventory_condition_movements
         WHERE transfer_group_id IS NOT NULL AND reference = 'TEST-TRANSFER') <> 2 THEN
    RAISE EXCEPTION 'Condition transfer failed';
  END IF;
END;
$transfer$;

-- Unknown receipt cost is rejected; repair expense is not used as inventory cost.
DO $unknown_cost$
BEGIN
  BEGIN
    PERFORM public.record_condition_stock_movement(
      :'product_id'::uuid, 'refurbished', 'receive', 1, NULL, 'unknown',
      'TEST-UNKNOWN-RECEIVE', 'unknown cost must remain unresolved'
    );
    RAISE EXCEPTION 'Expected unknown purchase cost to be rejected';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Verified receipt cost required' THEN RAISE; END IF;
  END;
END;
$unknown_cost$;

-- Repair receipt is idempotent and enters hold before approval.
INSERT INTO public.device_repairs(
  id, product_id, device_category, manufacturer, model_part_number,
  date_sent, repair_cost
) VALUES (
  :'repair_id', :'product_id', 'vfd', 'FixtureCo', 'INV2-VFD',
  DATE '2026-01-01', 125
);
UPDATE public.device_repairs
SET status = 'received', date_received = DATE '2026-01-02'
WHERE id = :'repair_id'::uuid;
SELECT public.receive_repair_inventory(:'repair_id'::uuid);
SELECT public.receive_repair_inventory(:'repair_id'::uuid);
DO $repair_return$
BEGIN
  IF (SELECT count(*) FROM public.inventory_repair_returns
      WHERE repair_id = :'repair_id'::uuid) <> 1
     OR (SELECT qty FROM public.inventory_condition_balances
         WHERE product_id = :'product_id'::uuid AND condition = 'inspection_hold') <> 1
     OR (SELECT count(*) FROM public.inventory_condition_movements
         WHERE repair_return_id = (
           SELECT id FROM public.inventory_repair_returns
           WHERE repair_id = :'repair_id'::uuid
         )) <> 1 THEN
    RAISE EXCEPTION 'Repair return was not idempotent';
  END IF;
END;
$repair_return$;
SELECT public.set_repair_inventory_inspection(
  (SELECT id FROM public.inventory_repair_returns WHERE repair_id = :'repair_id'::uuid),
  'approved',
  NULL
);
SELECT public.set_repair_inventory_inspection(
  (SELECT id FROM public.inventory_repair_returns WHERE repair_id = :'repair_id'::uuid),
  'approved',
  NULL
);
DO $inspection$
BEGIN
  IF (SELECT qty FROM public.inventory_condition_balances
      WHERE product_id = :'product_id'::uuid AND condition = 'inspection_hold') <> 0
     OR (SELECT qty FROM public.inventory_condition_balances
         WHERE product_id = :'product_id'::uuid AND condition = 'refurbished') <> 3
     OR (SELECT cost_status FROM public.inventory_condition_balances
         WHERE product_id = :'product_id'::uuid AND condition = 'refurbished') <> 'unknown' THEN
    RAISE EXCEPTION 'Repair approval did not preserve unknown valuation';
  END IF;
END;
$inspection$;

-- Serialized issuance is locked and cannot be repeated.
INSERT INTO public.inventory_units(
  id, product_id, serial_number, condition, status, unit_cost
) VALUES (
  :'serialized_unit_id', :'product_id', 'INV2-SERIAL-001', 'new', 'available', 20
);
SELECT public.record_serialized_condition_issue(
  :'serialized_unit_id'::uuid, 'TEST-SERIAL-ISSUE', 'serialized issue',
  'project', NULL, :'project_id'::uuid, NULL, NULL, NULL
);
DO $serialized$
BEGIN
  BEGIN
    PERFORM public.record_serialized_condition_issue(
      :'serialized_unit_id'::uuid, 'TEST-SERIAL-DUPLICATE', 'duplicate issue',
      NULL, NULL, NULL, NULL, NULL, NULL
    );
    RAISE EXCEPTION 'Expected duplicate serialized issue to be rejected';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Serialized inventory unit is not available' THEN RAISE; END IF;
  END;
  IF (SELECT status FROM public.inventory_units WHERE id = :'serialized_unit_id'::uuid)
       <> 'installed'
     OR (SELECT count(*) FROM public.inventory_installations
         WHERE inventory_unit_id = :'serialized_unit_id'::uuid
           AND removed_at IS NULL) <> 1 THEN
    RAISE EXCEPTION 'Serialized installation history failed';
  END IF;
END;
$serialized$;

-- Employee and unapproved accounts cannot mutate inventory.
SELECT set_config('request.jwt.claim.sub', :'approved_employee_id', true);
DO $unauthorized$
BEGIN
  BEGIN
    PERFORM public.record_condition_stock_movement(
      :'product_id'::uuid, 'new', 'issue', 1, NULL, 'unknown',
      'TEST-UNAUTHORIZED', 'must fail'
    );
    RAISE EXCEPTION 'Expected employee inventory mutation to be rejected';
  EXCEPTION WHEN insufficient_privilege OR raise_exception THEN
    NULL;
  END;
END;
$unauthorized$;

SELECT set_config('request.jwt.claim.sub', :'unapproved_employee_id', true);
DO $unapproved$
BEGIN
  BEGIN
    PERFORM public.record_condition_stock_movement(
      :'product_id'::uuid, 'new', 'issue', 1, NULL, 'unknown',
      'TEST-UNAPPROVED', 'must fail'
    );
    RAISE EXCEPTION 'Expected unapproved inventory mutation to be rejected';
  EXCEPTION WHEN insufficient_privilege OR raise_exception THEN
    NULL;
  END;
END;
$unapproved$;

SELECT set_config('request.jwt.claim.sub', :'approved_owner_id', true);
INSERT INTO public.shift_reports(
  id, report_date, shift_name, tasks, status, created_by
) VALUES (
  :'shift_report_id', CURRENT_DATE, 'Inventory 2.0 Test Shift',
  jsonb_build_array(jsonb_build_object(
    'title', 'Fixture task',
    'notes', '',
    'items', jsonb_build_array(jsonb_build_object(
      'product_id', :'product_id', 'qty', 1
    ))
  )),
  'draft', :'approved_owner_id'
);
SELECT public.submit_shift_report(:'shift_report_id'::uuid);
DO $shift$
BEGIN
  IF (SELECT status FROM public.shift_reports WHERE id = :'shift_report_id'::uuid) <> 'submitted'
     OR (SELECT qty FROM public.inventory WHERE product_id = :'product_id'::uuid) <> 2
     OR (SELECT count(*) FROM public.stock_movements
         WHERE reference = 'Shift report ' || :'shift_report_id') <> 1 THEN
    RAISE EXCEPTION 'Shift-report inventory deduction compatibility failed';
  END IF;
END;
$shift$;

ROLLBACK;
