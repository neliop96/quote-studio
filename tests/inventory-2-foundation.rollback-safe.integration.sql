\set ON_ERROR_STOP on
\set QUIET on

-- Run only against an isolated local database or STAGING after separate
-- approval. All fixture rows roll back. This version never inserts or updates
-- device_repairs, so the repair-number sequence is not advanced.
-- Deferred repair and inspection workflows are not exercised.
\set product_id 'b5d7a2a4-6cb2-4c5f-9f4d-6dca3f034d31'
\set customer_id 'c6e8b3b5-7dc3-4d60-a05e-7edb4f145e42'
\set project_id 'd7f9c4c6-8ed4-4e71-b16f-8fec50256f53'
\set approved_owner_id '7b49f0ba-40e4-4ff1-8dec-eee9f8b012c7'

BEGIN;

SELECT set_config('quote_studio.test_inventory_product', :'product_id', true);
SELECT set_config('quote_studio.test_inventory_customer', :'customer_id', true);
SELECT set_config('request.jwt.claim.sub', :'approved_owner_id', true);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'approved_owner_id', 'role', 'authenticated')::text,
  true
);

INSERT INTO public.products( 
  id, part, category, subcategory, description, price, active
) VALUES (
  :'product_id', 'INV2-SAFE-FIXTURE', 'Test', 'Inventory',
  'Rollback-safe Inventory 2.0 fixture', 0, true
);
SELECT public.set_inventory_product_tracking(:'product_id'::uuid, 'bulk');
INSERT INTO public.customers(id, name)
VALUES (:'customer_id', 'Rollback-safe Inventory 2.0 fixture');
INSERT INTO public.projects(id, name, items, created_by)
VALUES (
  :'project_id',
  'Rollback-safe Inventory 2.0 fixture',
  jsonb_build_array(jsonb_build_object('product_id', :'product_id', 'qty', 1)),
  :'approved_owner_id'
);

-- Legacy receipt and issue.
SELECT public.record_stock_movement(
  :'product_id'::uuid, 'receive', 5, 10, 'SAFE-LEGACY-RECEIVE', 'safe legacy receipt'
);
SELECT public.record_stock_movement(
  :'product_id'::uuid, 'issue', 2, NULL, 'SAFE-LEGACY-ISSUE', 'safe legacy issue'
);

DO $legacy$
BEGIN
  IF (SELECT qty FROM public.inventory
      WHERE product_id = current_setting('quote_studio.test_inventory_product')::uuid) <> 3
     OR (SELECT qty FROM public.inventory_condition_balances
         WHERE product_id = current_setting('quote_studio.test_inventory_product')::uuid
           AND condition = 'legacy_unclassified') <> 3 THEN
    RAISE EXCEPTION 'Rollback-safe legacy compatibility failed';
  END IF;
END;
$legacy$;

-- New-condition weighted-average receipt and issue with a destination.
SELECT public.record_condition_stock_movement(
  :'product_id'::uuid, 'new', 'receive', 10, 20, 'verified',
  'SAFE-NEW-RECEIVE', 'safe new receipt'
);
SELECT public.record_condition_stock_issue(
  :'product_id'::uuid, 'new', 3, 'SAFE-NEW-ISSUE', 'safe new issue',
  'customer', :'customer_id'::uuid, NULL, NULL, NULL, NULL
);

DO $new_stock$
BEGIN
  IF (SELECT qty FROM public.inventory_condition_balances
      WHERE product_id = current_setting('quote_studio.test_inventory_product')::uuid
        AND condition = 'new') <> 7
     OR (SELECT avg_cost FROM public.inventory_condition_balances
         WHERE product_id = current_setting('quote_studio.test_inventory_product')::uuid
           AND condition = 'new') <> 20
     OR (SELECT count(*) FROM public.inventory_issue_destinations
         WHERE destination_type = 'customer'
           AND customer_id = current_setting('quote_studio.test_inventory_customer')::uuid) <> 1 THEN
    RAISE EXCEPTION 'Rollback-safe new stock compatibility failed';
  END IF;
END;
$new_stock$;

-- Condition transfer and unknown-cost rejection.
SELECT public.transfer_condition_stock(
  :'product_id'::uuid, 'new', 'refurbished', 2,
  'SAFE-TRANSFER', 'safe condition transfer'
);

DO $unknown_cost$
BEGIN
  BEGIN
    PERFORM public.record_condition_stock_movement(
      current_setting('quote_studio.test_inventory_product')::uuid,
      'refurbished', 'receive', 1, NULL, 'unknown',
      'SAFE-UNKNOWN', 'unknown cost must remain unresolved'
    );
    RAISE EXCEPTION 'Unknown receipt cost was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    IF SQLERRM <> 'Verified receipt cost required' THEN RAISE; END IF;
  END;
END;
$unknown_cost$;

-- The transaction rollback removes every fixture, ledger row, destination,
-- balance, and repair-return row created by this script. It does not reset or
-- advance any shared sequence.
ROLLBACK;
