\set ON_ERROR_STOP on
BEGIN;

SELECT set_config('quote_studio.test_owner', :'approved_owner_id', true);
SELECT set_config('quote_studio.test_manager', :'approved_manager_id', true);
SELECT set_config('quote_studio.test_employee', :'approved_employee_id', true);
SELECT set_config('quote_studio.test_viewer', :'approved_viewer_id', true);
SELECT set_config('quote_studio.test_unapproved', :'unapproved_employee_id', true);

DO $fixtures$
DECLARE
  expected record;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Integration checks must run as local postgres';
  END IF;
  IF to_regclass('public.device_repairs') IS NULL THEN
    RAISE EXCEPTION 'Apply the revised Repair Tracking Phase 1 migration to local Supabase first';
  END IF;
  FOR expected IN
    SELECT * FROM (VALUES
      (current_setting('quote_studio.test_owner')::uuid, 'owner', true),
      (current_setting('quote_studio.test_manager')::uuid, 'manager', true),
      (current_setting('quote_studio.test_employee')::uuid, 'employee', true),
      (current_setting('quote_studio.test_viewer')::uuid, 'viewer', true),
      (current_setting('quote_studio.test_unapproved')::uuid, 'employee', false)
    ) AS fixture(user_id, expected_role, approved)
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = expected.user_id AND role = expected.expected_role
    ) THEN
      RAISE EXCEPTION 'Missing local % profile fixture: %', expected.expected_role, expected.user_id;
    END IF;
    IF expected.approved IS DISTINCT FROM EXISTS (
      SELECT 1 FROM quote_studio_account_private.account_approvals AS approval
      WHERE approval.user_id = expected.user_id AND approval.revoked_at IS NULL
    ) THEN
      RAISE EXCEPTION 'Approval state does not match local fixture %', expected.user_id;
    END IF;
  END LOOP;
END;
$fixtures$;

SELECT set_config(
  'request.jwt.claim.sub', current_setting('quote_studio.test_owner'), true
);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', current_setting('quote_studio.test_owner'), 'role', 'authenticated')::text,
  true
);

-- Repeated serial numbers are distinct repair events. The December/January pair
-- verifies inclusive reporting by date_sent, independent of status changes.
INSERT INTO public.device_repairs (
  id, device_category, manufacturer, model_part_number, serial_number,
  date_sent, repair_cost
) VALUES
  ('a88d9c0e-4798-4a14-9f4d-6dca3f034d31', 'vfd', 'FixtureCo', 'VFD-1', 'REPEAT-SERIAL', '2025-12-31', 100),
  ('fa38bc96-e1be-4c54-8238-4a0ed478dada', 'vfd', 'FixtureCo', 'VFD-1', 'REPEAT-SERIAL', '2026-01-01', 50),
  ('ed3b2d62-3567-4b04-b3c4-5c0ef8c62241', 'motor', 'OtherCo', 'M-2', 'MOTOR-1', '2025-12-15', NULL),
  ('27ae6bb0-05a0-4cdf-9830-d943ca743cf3', 'vfd', 'FixtureCo', 'VFD-2', 'VFD-2', '2026-01-02', 75),
  ('95e762b9-b744-4cd7-97d7-a88816c86440', 'plc', 'OtherCo', 'PLC-1', NULL, '2026-01-03', 30),
  ('7df8a1be-87d1-4481-8201-1248b7bda895', 'VFD', 'FixtureCo', 'VFD-3', 'VFD-3', '2026-02-01', 20),
  ('9d31e15f-ae03-45af-a384-cc1968fa200e', 'vfd', 'FixtureCo', 'VFD-4', 'VFD-4', '2026-02-02', NULL),
  ('ed8b2d5a-8da8-4738-8ea1-3d5d9c411225', 'motor', 'OtherCo', 'M-3', 'MOTOR-2', '2026-01-10', 10);

DO $numbering$
BEGIN
  IF (SELECT count(DISTINCT repair_number) FROM public.device_repairs) <> 8
     OR (SELECT count(*) FROM public.device_repairs WHERE date_received IS NULL) <> 8
     OR EXISTS (
       SELECT 1 FROM public.device_repairs
       WHERE repair_number !~ '^REP-[0-9]{8,}$'
          OR created_by IS DISTINCT FROM current_setting('quote_studio.test_owner')::uuid
          OR updated_by IS DISTINCT FROM current_setting('quote_studio.test_owner')::uuid
          OR created_at IS DISTINCT FROM updated_at
     ) THEN
    RAISE EXCEPTION 'Repair numbers must be generated and audit fields initialized by the database';
  END IF;
  IF (SELECT count(*) FROM public.device_repairs WHERE serial_number = 'REPEAT-SERIAL') <> 2 THEN
    RAISE EXCEPTION 'The same serial number must support multiple repair events';
  END IF;
END;
$numbering$;

DO $invalid_dates$
BEGIN
  BEGIN
    INSERT INTO public.device_repairs(device_category, manufacturer, model_part_number, date_sent)
    VALUES ('vfd', 'FixtureCo', 'BAD-NULL-DATE', NULL);
    RAISE EXCEPTION 'Expected missing date_sent to be rejected';
  EXCEPTION WHEN not_null_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.device_repairs(device_category, manufacturer, model_part_number, date_sent, date_received)
    VALUES ('vfd', 'FixtureCo', 'BAD-ORDER', '2026-03-02', '2026-03-01');
    RAISE EXCEPTION 'Expected date_received before date_sent to be rejected';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.device_repairs(device_category, manufacturer, model_part_number, date_sent)
    VALUES ('vfd', 'FixtureCo', 'BAD-RECEIVED', '2026-03-01');
    UPDATE public.device_repairs SET status = 'received'
    WHERE model_part_number = 'BAD-RECEIVED';
    RAISE EXCEPTION 'Expected received status without date_received to be rejected';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.device_repairs(device_category, manufacturer, model_part_number, date_sent)
    VALUES ('vfd', 'FixtureCo', 'BAD-RETURNED', '2026-03-01');
    UPDATE public.device_repairs SET status = 'returned_unrepaired'
    WHERE model_part_number = 'BAD-RETURNED';
    RAISE EXCEPTION 'Expected returned_unrepaired without date_received to be rejected';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.device_repairs(device_category, manufacturer, model_part_number, date_sent, date_received)
    VALUES ('vfd', 'FixtureCo', 'BAD-SENT-RECEIVED', '2026-03-01', '2026-03-02');
    RAISE EXCEPTION 'Expected sent status with date_received to be rejected';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.device_repairs(device_category, manufacturer, model_part_number, date_sent, status)
    VALUES ('vfd', 'FixtureCo', 'BAD-START', '2026-03-01', 'in_repair');
    RAISE EXCEPTION 'Expected new repair outside sent status to be rejected';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END;
$invalid_dates$;

-- Null date_received is valid while outstanding. Terminal outcomes may close
-- without claiming physical receipt; returned outcomes require a received date.
UPDATE public.device_repairs SET status = 'received', date_received = '2025-12-20'
WHERE id = 'ed3b2d62-3567-4b04-b3c4-5c0ef8c62241';
UPDATE public.device_repairs SET status = 'in_repair'
WHERE id = '27ae6bb0-05a0-4cdf-9830-d943ca743cf3';
UPDATE public.device_repairs SET status = 'received', date_received = '2026-01-05'
WHERE id = '27ae6bb0-05a0-4cdf-9830-d943ca743cf3';
UPDATE public.device_repairs SET status = 'returned_unrepaired', date_received = '2026-01-16'
WHERE id = 'ed8b2d5a-8da8-4738-8ea1-3d5d9c411225';
UPDATE public.device_repairs SET status = 'beyond_repair'
WHERE id = '7df8a1be-87d1-4481-8201-1248b7bda895';
UPDATE public.device_repairs SET status = 'cancelled'
WHERE id = '9d31e15f-ae03-45af-a384-cc1968fa200e';

DO $lifecycle$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.device_repairs
    WHERE id IN ('7df8a1be-87d1-4481-8201-1248b7bda895', '9d31e15f-ae03-45af-a384-cc1968fa200e')
      AND date_received IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'beyond_repair and cancelled close without falsely recording receipt';
  END IF;
  BEGIN
    UPDATE public.device_repairs SET status = 'sent'
    WHERE id = 'ed3b2d62-3567-4b04-b3c4-5c0ef8c62241';
    RAISE EXCEPTION 'Expected closed repair status to be terminal';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END;
$lifecycle$;

DO $reporting$
DECLARE
  annual_total integer;
  annual_vfd integer;
  date_window_total integer;
  outstanding_total integer;
  average_turnaround numeric;
  repair_cost_total numeric;
BEGIN
  SELECT count(*) INTO annual_total FROM public.device_repairs
  WHERE date_sent >= DATE '2025-01-01' AND date_sent < DATE '2026-01-01';
  IF annual_total <> 2 THEN RAISE EXCEPTION 'Annual counts use date_sent'; END IF;
  SELECT count(*) INTO annual_total FROM public.device_repairs
  WHERE date_sent >= DATE '2026-01-01' AND date_sent < DATE '2027-01-01';
  IF annual_total <> 6 THEN RAISE EXCEPTION 'Annual total repair count is incorrect'; END IF;

  SELECT count(*) INTO annual_vfd FROM public.device_repairs
  WHERE date_sent >= DATE '2026-01-01' AND date_sent < DATE '2027-01-01'
    AND device_category = 'vfd';
  IF annual_vfd <> 4 THEN RAISE EXCEPTION 'Annual VFD count must filter device_category = ''vfd'''; END IF;

  SELECT count(*) INTO date_window_total FROM public.device_repairs
  WHERE date_sent BETWEEN DATE '2025-12-31' AND DATE '2026-01-01';
  IF date_window_total <> 2 THEN
    RAISE EXCEPTION 'December-to-January range is inclusive and counts each repair event once';
  END IF;

  IF (SELECT count(*) FROM public.device_repairs
      WHERE device_category = 'vfd' AND manufacturer = 'FixtureCo') <> 5 THEN
    RAISE EXCEPTION 'Repairs by device category and manufacturer report wrong totals';
  END IF;

  SELECT count(*) INTO outstanding_total FROM public.device_repairs
  WHERE status IN ('sent', 'in_repair');
  IF outstanding_total <> 3 THEN RAISE EXCEPTION 'Outstanding repair count is incorrect'; END IF;

  SELECT avg(date_received - date_sent) INTO average_turnaround
  FROM public.device_repairs
  WHERE date_received IS NOT NULL AND status IN ('received', 'returned_unrepaired');
  IF average_turnaround <> 14::numeric / 3 THEN
    RAISE EXCEPTION 'Average turnaround includes returned devices only';
  END IF;

  SELECT sum(repair_cost) INTO repair_cost_total FROM public.device_repairs;
  IF repair_cost_total <> 285 THEN RAISE EXCEPTION 'Repair cost total is incorrect'; END IF;
END;
$reporting$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('quote_studio.test_employee'), true);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', current_setting('quote_studio.test_employee'), 'role', 'authenticated')::text,
  true
);

DO $employee_access$
DECLARE
  visible_count integer;
  actual_updater uuid;
BEGIN
  SELECT count(*) INTO visible_count FROM public.device_repairs;
  IF visible_count <> 8 THEN
    RAISE EXCEPTION 'Approved user must be able to read all repair records';
  END IF;
  UPDATE public.device_repairs
  SET notes = 'Cross-user employee edit'
  WHERE id = 'a88d9c0e-4798-4a14-9f4d-6dca3f034d31';
  SELECT updated_by INTO actual_updater FROM public.device_repairs
  WHERE id = 'a88d9c0e-4798-4a14-9f4d-6dca3f034d31';
  IF actual_updater IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Employee cross-user edit must record the authenticated updater';
  END IF;

  BEGIN
    UPDATE public.device_repairs SET updated_by = current_setting('quote_studio.test_owner')::uuid
    WHERE id = 'a88d9c0e-4798-4a14-9f4d-6dca3f034d31';
    RAISE EXCEPTION 'Expected updated_by forgery to be rejected';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.device_repairs SET updated_at = now()
    WHERE id = 'a88d9c0e-4798-4a14-9f4d-6dca3f034d31';
    RAISE EXCEPTION 'Expected updated_at forgery to be rejected';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.device_repairs SET repair_number = 'REP-99999999'
    WHERE id = 'a88d9c0e-4798-4a14-9f4d-6dca3f034d31';
    RAISE EXCEPTION 'Expected repair-number forgery to be rejected';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.device_repairs SET date_sent = '2025-12-30'
    WHERE id = 'a88d9c0e-4798-4a14-9f4d-6dca3f034d31';
    RAISE EXCEPTION 'Expected reporting date mutation to be rejected';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.device_repairs(
      device_category, manufacturer, model_part_number, date_sent, created_by
    ) VALUES ('vfd', 'FixtureCo', 'FORGED', '2026-03-01', auth.uid());
    RAISE EXCEPTION 'Expected created_by forgery to be rejected';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM public.device_repairs
    WHERE id = 'a88d9c0e-4798-4a14-9f4d-6dca3f034d31';
    RAISE EXCEPTION 'Expected unrestricted deletion to be denied';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$employee_access$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('quote_studio.test_manager'), true);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', current_setting('quote_studio.test_manager'), 'role', 'authenticated')::text,
  true
);
DO $manager_access$
BEGIN
  UPDATE public.device_repairs SET notes = 'Manager cross-user edit'
  WHERE id = 'fa38bc96-e1be-4c54-8238-4a0ed478dada';
  IF NOT FOUND THEN RAISE EXCEPTION 'Manager must be able to edit another user''s repair'; END IF;
END;
$manager_access$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('quote_studio.test_viewer'), true);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', current_setting('quote_studio.test_viewer'), 'role', 'authenticated')::text,
  true
);
DO $viewer_access$
DECLARE
  visible_count integer;
  changed_count integer;
BEGIN
  SELECT count(*) INTO visible_count FROM public.device_repairs;
  IF visible_count <> 8 THEN RAISE EXCEPTION 'Approved viewer must be able to read all repairs'; END IF;
  UPDATE public.device_repairs SET notes = 'Viewer edit'
  WHERE id = 'a88d9c0e-4798-4a14-9f4d-6dca3f034d31';
  GET DIAGNOSTICS changed_count = ROW_COUNT;
  IF changed_count <> 0 THEN RAISE EXCEPTION 'Expected viewer cannot edit'; END IF;
END;
$viewer_access$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('quote_studio.test_unapproved'), true);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', current_setting('quote_studio.test_unapproved'), 'role', 'authenticated')::text,
  true
);
DO $unapproved_access$
DECLARE
  visible_count integer;
BEGIN
  SELECT count(*) INTO visible_count FROM public.device_repairs;
  IF visible_count <> 0 THEN RAISE EXCEPTION 'unapproved account cannot read records'; END IF;
  BEGIN
    INSERT INTO public.device_repairs(device_category, manufacturer, model_part_number, date_sent)
    VALUES ('vfd', 'FixtureCo', 'UNAPPROVED', '2026-03-01');
    RAISE EXCEPTION 'Unapproved account must not create repair records';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$unapproved_access$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('quote_studio.test_owner'), true);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', current_setting('quote_studio.test_owner'), 'role', 'authenticated')::text,
  true
);
DO $owner_access$
BEGIN
  UPDATE public.device_repairs SET notes = 'Owner management edit'
  WHERE id = 'fa38bc96-e1be-4c54-8238-4a0ed478dada';
  IF NOT FOUND THEN RAISE EXCEPTION 'Owner/Admin must retain management access'; END IF;
END;
$owner_access$;

ROLLBACK;
