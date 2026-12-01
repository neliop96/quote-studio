\set ON_ERROR_STOP on
\set QUIET on

-- PostgreSQL 17: run as postgres only after separate approval in isolated
-- local PostgreSQL or STAGING. Supply an existing approved owner ID. UUID
-- fixtures and all writes roll back; no repair rows or sequences are used.
\set approved_owner_id '7b49f0ba-40e4-4ff1-8dec-eee9f8b012c7'
\set bulk_id '6ea78022-eaf3-4f4a-9eaf-66db60437f81'
\set serialized_id '60440515-9353-4e15-9197-9c2ce92df8cc'
\set unknown_id 'a371175d-a6aa-4228-a999-8c4678434a74'
\set report_id 'b77ff079-b903-406c-92c7-ab2a56b51cb6'
\set valid_report_id '508480b3-2b9e-4c18-b9ab-d43996de1d6c'

BEGIN;
SELECT set_config('request.jwt.claim.sub', :'approved_owner_id', true);
SELECT set_config('request.jwt.claims', json_build_object('sub', :'approved_owner_id', 'role', 'authenticated')::text, true);
SELECT set_config('quote_studio.test_bulk', :'bulk_id', true);
SELECT set_config('quote_studio.test_serialized', :'serialized_id', true);
SELECT set_config('quote_studio.test_unknown', :'unknown_id', true);
SELECT set_config('quote_studio.test_report', :'report_id', true);
SELECT set_config('quote_studio.test_valid_report', :'valid_report_id', true);

DO $preflight$
BEGIN
  IF current_user <> 'postgres' OR NOT quote_studio_account_private.is_account_approved()
     OR NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'owner') THEN
    RAISE EXCEPTION 'An approved existing owner and postgres session are required';
  END IF;
  IF EXISTS (SELECT 1 FROM public.profiles WHERE id = '0adf3e5b-2b89-4073-8ef5-79417a5348f9'::uuid) THEN
    RAISE EXCEPTION 'Unapproved fixture identity already exists';
  END IF;
  IF to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)') IS NOT NULL
     OR to_regprocedure('quote_studio_inventory_private.record_stock_movement_compat(uuid,text,integer,numeric,text,text)') IS NULL THEN
    RAISE EXCEPTION 'Private overload safety migration is missing';
  END IF;
END;
$preflight$;

INSERT INTO public.products(id, part, category, subcategory, description, price, active)
VALUES (:'bulk_id', 'INV2-BULK-SAFE', 'Test', 'Inventory', 'Bulk fixture', 0, true),
       (:'serialized_id', 'INV2-SERIAL-SAFE', 'Test', 'Inventory', 'Serialized fixture', 0, true),
       (:'unknown_id', 'INV2-UNKNOWN-SAFE', 'Test', 'Inventory', 'Unclassified fixture', 0, true);

SET LOCAL ROLE authenticated;
SELECT public.set_inventory_product_tracking(:'bulk_id'::uuid, 'bulk');
SELECT public.set_inventory_product_tracking(:'serialized_id'::uuid, 'serialized');
SELECT public.record_stock_movement(:'bulk_id'::uuid, 'receive', 4, 10, 'SAFE-BULK', '');
SELECT public.record_condition_stock_movement(:'bulk_id'::uuid, 'new', 'receive', 2, 15, 'verified', 'SAFE-NEW', '');
SELECT public.record_condition_stock_issue(:'bulk_id'::uuid, 'new', 1, 'SAFE-ISSUE', '');

DO $denials$
DECLARE
  v_id uuid;
  v_call integer;
  v_expected text;
BEGIN
  FOREACH v_id IN ARRAY ARRAY[
    current_setting('quote_studio.test_unknown')::uuid,
    current_setting('quote_studio.test_serialized')::uuid
  ] LOOP
    FOR v_call IN 1..4 LOOP
      BEGIN
        CASE v_call
          WHEN 1 THEN PERFORM public.record_stock_movement(v_id, 'receive', 1, 10, '', '');
          WHEN 2 THEN PERFORM public.record_stock_movement(v_id, 'issue', 1, NULL, '', '');
          WHEN 3 THEN PERFORM public.record_condition_stock_movement(v_id, 'new', 'receive', 1, 10, 'verified', '', '');
          WHEN 4 THEN PERFORM public.record_condition_stock_issue(v_id, 'new', 1, '', '');
        END CASE;
        RAISE EXCEPTION 'Unclassified or serialized bulk movement was accepted';
      EXCEPTION WHEN SQLSTATE '22023' THEN
        IF SQLERRM <> 'Product must be classified as bulk before stock movement' THEN RAISE; END IF;
      END;
    END LOOP;
  END LOOP;
  BEGIN
    PERFORM public.record_condition_stock_movement(
      current_setting('quote_studio.test_bulk')::uuid, 'inspection_hold', 'receive', 1, 10, 'verified', '', ''
    );
    RAISE EXCEPTION 'Inspection hold movement was accepted';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    IF SQLERRM <> 'Deferred inventory workflow is disabled' THEN RAISE; END IF;
  END;
  FOREACH v_expected IN ARRAY ARRAY[
    'public.record_serialized_condition_receipt(uuid,text,text,numeric,text,text)',
    'public.record_serialized_condition_issue(uuid,text,text,text,uuid,uuid,text,text,text)',
    'public.transfer_condition_stock(uuid,text,text,integer,text,text)',
    'public.receive_repair_inventory(uuid)',
    'public.set_repair_inventory_inspection(uuid,text,text)'
  ] LOOP
    IF has_function_privilege('authenticated', v_expected, 'EXECUTE')
       OR has_function_privilege('anon', v_expected, 'EXECUTE')
       OR has_function_privilege('service_role', v_expected, 'EXECUTE') THEN
      RAISE EXCEPTION 'Deferred function remains executable: %', v_expected;
    END IF;
  END LOOP;
  BEGIN
    PERFORM public.transfer_condition_stock(current_setting('quote_studio.test_bulk')::uuid, 'new', 'refurbished', 1, '', 'test');
    RAISE EXCEPTION 'Deferred transfer was accepted';
  EXCEPTION WHEN insufficient_privilege THEN
    IF SQLERRM NOT LIKE 'permission denied for function transfer_condition_stock%' THEN RAISE; END IF;
  END;
END;
$denials$;
RESET ROLE;

-- A six-argument private call resolves to the single seven-argument helper.
SELECT quote_studio_inventory_private.record_stock_movement(:'bulk_id'::uuid, 'issue', 1, NULL::numeric, 'SAFE-SIX', '');

DO $serial_trigger$
BEGIN
  BEGIN
    INSERT INTO public.inventory_units(product_id, serial_number, condition, status)
    VALUES (current_setting('quote_studio.test_bulk')::uuid, 'INV2-NOT-BULK', 'new', 'available');
    RAISE EXCEPTION 'Serial number added to bulk product';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    IF SQLERRM <> 'Product must be classified as serialized before adding a serial number' THEN RAISE; END IF;
  END;
END;
$serial_trigger$;

DO $reconciliation$
DECLARE
  v_product uuid := current_setting('quote_studio.test_bulk')::uuid;
BEGIN
  UPDATE public.inventory SET qty = qty + 1 WHERE product_id = v_product;
  BEGIN
    PERFORM public.record_stock_movement(v_product, 'issue', 1, NULL, '', '');
    RAISE EXCEPTION 'Unreconciled legacy movement was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    IF SQLERRM <> 'Legacy inventory requires reconciliation before stock movement' THEN RAISE; END IF;
  END;
  UPDATE public.inventory SET qty = qty - 1 WHERE product_id = v_product;
END;
$reconciliation$;

INSERT INTO public.inventory_units(product_id, serial_number, condition, status)
VALUES (:'serialized_id', 'INV2-SAFE-SERIAL-001', 'new', 'available');
INSERT INTO public.shift_reports(id, report_date, shift_name, tasks, status, created_by)
VALUES (:'report_id', CURRENT_DATE, 'Inventory safety test',
  jsonb_build_array(jsonb_build_object('title', 'test', 'notes', '',
    'items', jsonb_build_array(
      jsonb_build_object('product_id', :'bulk_id', 'qty', 1),
      jsonb_build_object('product_id', :'serialized_id', 'qty', 1)))),
  'draft', :'approved_owner_id'),
 (:'valid_report_id', CURRENT_DATE, 'Inventory bulk test',
  jsonb_build_array(jsonb_build_object('title', 'test', 'notes', '',
    'items', jsonb_build_array(jsonb_build_object('product_id', :'bulk_id', 'qty', 1)))),
  'draft', :'approved_owner_id');

SET LOCAL ROLE authenticated;
DO $shift$
BEGIN
  BEGIN
    PERFORM public.submit_shift_report(current_setting('quote_studio.test_report')::uuid);
    RAISE EXCEPTION 'Shift containing serialized stock was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    IF SQLERRM <> 'Product must be classified as bulk before stock movement' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.set_inventory_product_tracking(current_setting('quote_studio.test_serialized')::uuid, 'bulk');
    RAISE EXCEPTION 'Serialized product was reclassified as bulk';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    IF SQLERRM <> 'Product has serialized units and cannot be classified as bulk' THEN RAISE; END IF;
  END;
END;
$shift$;
SELECT public.submit_shift_report(:'valid_report_id'::uuid);
SELECT set_config('request.jwt.claim.sub', '0adf3e5b-2b89-4073-8ef5-79417a5348f9', true);
SELECT set_config('request.jwt.claims', '{"sub":"0adf3e5b-2b89-4073-8ef5-79417a5348f9","role":"authenticated"}', true);
DO $unapproved$
BEGIN
  BEGIN
    PERFORM public.set_inventory_product_tracking(current_setting('quote_studio.test_unknown')::uuid, 'bulk');
    RAISE EXCEPTION 'Unapproved classification was accepted';
  EXCEPTION WHEN insufficient_privilege THEN
    IF SQLERRM <> 'Owner or admin permission required' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.record_condition_stock_movement(
      current_setting('quote_studio.test_bulk')::uuid, 'new', 'receive', 1, 10, 'verified', '', ''
    );
    RAISE EXCEPTION 'Unapproved inventory movement was accepted';
  EXCEPTION WHEN insufficient_privilege THEN
    IF SQLERRM <> 'Inventory change permission required' THEN RAISE; END IF;
  END;
END;
$unapproved$;
RESET ROLE;

DO $assertions$
BEGIN
  IF (SELECT qty FROM public.inventory WHERE product_id = current_setting('quote_studio.test_bulk')::uuid) IS DISTINCT FROM 2
     OR (SELECT qty FROM public.inventory_condition_balances WHERE product_id = current_setting('quote_studio.test_bulk')::uuid AND condition = 'legacy_unclassified') IS DISTINCT FROM 2
     OR (SELECT qty FROM public.inventory_condition_balances WHERE product_id = current_setting('quote_studio.test_bulk')::uuid AND condition = 'new') IS DISTINCT FROM 1
     OR (SELECT avg_cost FROM public.inventory_condition_balances WHERE product_id = current_setting('quote_studio.test_bulk')::uuid AND condition = 'new') IS DISTINCT FROM 15::numeric
     OR (SELECT count(*) FROM public.stock_movements WHERE product_id = current_setting('quote_studio.test_bulk')::uuid) <> 3
     OR (SELECT count(*) FROM public.inventory_condition_movements WHERE product_id = current_setting('quote_studio.test_bulk')::uuid) <> 5
     OR (SELECT status FROM public.shift_reports WHERE id = current_setting('quote_studio.test_report')::uuid) IS DISTINCT FROM 'draft'
     OR (SELECT status FROM public.shift_reports WHERE id = current_setting('quote_studio.test_valid_report')::uuid) IS DISTINCT FROM 'submitted'
     OR EXISTS (SELECT 1 FROM public.inventory_condition_balances WHERE product_id IN (
       current_setting('quote_studio.test_unknown')::uuid, current_setting('quote_studio.test_serialized')::uuid
     )) THEN
    RAISE EXCEPTION 'Inventory safety transaction changed unexpected quantities, costs, or history';
  END IF;
END;
$assertions$;
ROLLBACK;
