-- Repair Tracking Phase 1: one row per industrial device repair event.
-- STAGING ONLY: target project bzejwackkozoqqrxfnrz after separate approval.
-- Requires 20261102010000_account_approval_hardening.sql.
-- Independent of Inventory. Annual reporting is based on date_sent.
BEGIN;

DO $preflight$
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run this migration as postgres' USING ERRCODE = '42501';
  END IF;
  IF current_setting('server_version_num')::integer < 170000 THEN
    RAISE EXCEPTION 'PostgreSQL 17 or newer is required';
  END IF;
  IF to_regclass('public.profiles') IS NULL
     OR to_regprocedure('auth.uid()') IS NULL
     OR to_regprocedure('public.is_admin()') IS NULL
     OR to_regprocedure('quote_studio_account_private.is_account_approved()') IS NULL THEN
    RAISE EXCEPTION 'Account approval hardening and profile authorization must be installed first';
  END IF;
  IF to_regclass('public.device_repairs') IS NOT NULL
     OR to_regclass('public.repair_records') IS NOT NULL
     OR to_regclass('public.vfd_repair_reports') IS NOT NULL
     OR to_regclass('public.device_repairs_repair_number_seq') IS NOT NULL
     OR to_regprocedure('public.device_repairs_guard()') IS NOT NULL THEN
    RAISE EXCEPTION 'Repair Tracking objects already exist; inspect before applying';
  END IF;
END;
$preflight$;

CREATE SEQUENCE public.device_repairs_repair_number_seq
  AS bigint START WITH 1 INCREMENT BY 1 NO CYCLE;
ALTER SEQUENCE public.device_repairs_repair_number_seq OWNER TO postgres;
REVOKE ALL ON SEQUENCE public.device_repairs_repair_number_seq
  FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE public.device_repairs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  repair_number text NOT NULL UNIQUE,
  device_category text NOT NULL
    CHECK (length(trim(device_category)) BETWEEN 1 AND 120),
  manufacturer text NOT NULL
    CHECK (length(trim(manufacturer)) BETWEEN 1 AND 160),
  model_part_number text NOT NULL
    CHECK (length(trim(model_part_number)) BETWEEN 1 AND 160),
  serial_number text,
  machine_production_line text,
  date_sent date NOT NULL,
  date_received date,
  repair_company text,
  failure_description text,
  repair_cost numeric(12, 2) CHECK (repair_cost IS NULL OR repair_cost >= 0),
  notes text,
  status text NOT NULL DEFAULT 'sent'
    CHECK (status IN (
      'sent', 'in_repair', 'received', 'returned_unrepaired',
      'beyond_repair', 'cancelled'
    )),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  updated_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (date_received IS NULL OR date_received >= date_sent),
  CHECK (status NOT IN ('received', 'returned_unrepaired') OR date_received IS NOT NULL),
  CHECK (status NOT IN ('sent', 'in_repair') OR date_received IS NULL),
  CHECK (serial_number IS NULL OR length(trim(serial_number)) BETWEEN 1 AND 160),
  CHECK (machine_production_line IS NULL OR length(trim(machine_production_line)) BETWEEN 1 AND 200),
  CHECK (repair_company IS NULL OR length(trim(repair_company)) BETWEEN 1 AND 200)
);
ALTER TABLE public.device_repairs OWNER TO postgres;
ALTER TABLE public.device_repairs ENABLE ROW LEVEL SECURITY;

CREATE INDEX device_repairs_date_sent_idx
  ON public.device_repairs(date_sent);
CREATE INDEX device_repairs_category_date_sent_idx
  ON public.device_repairs(device_category, date_sent);
CREATE INDEX device_repairs_manufacturer_date_sent_idx
  ON public.device_repairs(manufacturer, date_sent);
CREATE INDEX device_repairs_outstanding_idx
  ON public.device_repairs(date_sent)
  WHERE status IN ('sent', 'in_repair');
CREATE INDEX device_repairs_serial_number_idx
  ON public.device_repairs(serial_number)
  WHERE serial_number IS NOT NULL;

CREATE FUNCTION public.device_repairs_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  actor_id uuid := auth.uid();
  actor_role text;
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
CREATE TRIGGER device_repairs_guard
  BEFORE INSERT OR UPDATE ON public.device_repairs
  FOR EACH ROW EXECUTE FUNCTION public.device_repairs_guard();

REVOKE ALL PRIVILEGES ON TABLE public.device_repairs
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.device_repairs TO authenticated;
GRANT INSERT (
  device_category, manufacturer, model_part_number, serial_number,
  machine_production_line, date_sent, date_received, repair_company,
  failure_description, repair_cost, notes, status
) ON TABLE public.device_repairs TO authenticated;
GRANT UPDATE (
  device_category, manufacturer, model_part_number, serial_number,
  machine_production_line, date_received, repair_company, failure_description,
  repair_cost, notes, status
) ON TABLE public.device_repairs TO authenticated;

CREATE POLICY device_repairs_approved_account_gate
  ON public.device_repairs AS RESTRICTIVE FOR ALL TO authenticated
  USING (quote_studio_account_private.is_account_approved())
  WITH CHECK (quote_studio_account_private.is_account_approved());
CREATE POLICY device_repairs_read_approved_team
  ON public.device_repairs FOR SELECT TO authenticated
  USING (true);
CREATE POLICY device_repairs_insert_operational_roles
  ON public.device_repairs FOR INSERT TO authenticated
  WITH CHECK (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.profiles AS actor
      WHERE actor.id = auth.uid()
        AND actor.role IN ('manager', 'supervisor', 'user', 'employee')
    )
  );
CREATE POLICY device_repairs_update_operational_roles
  ON public.device_repairs FOR UPDATE TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.profiles AS actor
      WHERE actor.id = auth.uid()
        AND actor.role IN ('manager', 'supervisor', 'user', 'employee')
    )
  )
  WITH CHECK (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.profiles AS actor
      WHERE actor.id = auth.uid()
        AND actor.role IN ('manager', 'supervisor', 'user', 'employee')
    )
  );

DO $postconditions$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_class
    WHERE oid = 'public.device_repairs'::regclass
      AND relrowsecurity AND relowner = 'postgres'::regrole
  ) THEN
    RAISE EXCEPTION 'Repair table must be postgres-owned with RLS enabled';
  END IF;
  IF has_table_privilege('anon', 'public.device_repairs', 'SELECT')
     OR has_table_privilege('anon', 'public.device_repairs', 'INSERT')
     OR has_table_privilege('anon', 'public.device_repairs', 'UPDATE')
     OR has_table_privilege('anon', 'public.device_repairs', 'DELETE')
     OR has_table_privilege('anon', 'public.device_repairs', 'TRUNCATE')
     OR has_table_privilege('service_role', 'public.device_repairs', 'SELECT')
     OR has_table_privilege('service_role', 'public.device_repairs', 'INSERT')
     OR has_table_privilege('service_role', 'public.device_repairs', 'UPDATE')
     OR has_table_privilege('service_role', 'public.device_repairs', 'DELETE')
     OR has_table_privilege('service_role', 'public.device_repairs', 'TRUNCATE')
     OR has_sequence_privilege('anon', 'public.device_repairs_repair_number_seq', 'USAGE')
     OR has_sequence_privilege('anon', 'public.device_repairs_repair_number_seq', 'SELECT')
     OR has_sequence_privilege('anon', 'public.device_repairs_repair_number_seq', 'UPDATE')
     OR has_sequence_privilege('service_role', 'public.device_repairs_repair_number_seq', 'USAGE')
     OR has_sequence_privilege('service_role', 'public.device_repairs_repair_number_seq', 'SELECT')
     OR has_sequence_privilege('service_role', 'public.device_repairs_repair_number_seq', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.device_repairs', 'DELETE')
     OR has_table_privilege('authenticated', 'public.device_repairs', 'TRUNCATE')
     OR NOT has_table_privilege('authenticated', 'public.device_repairs', 'SELECT')
     OR NOT has_column_privilege('authenticated', 'public.device_repairs', 'device_category', 'INSERT')
     OR NOT has_column_privilege('authenticated', 'public.device_repairs', 'status', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.device_repairs', 'repair_number', 'INSERT')
     OR has_column_privilege('authenticated', 'public.device_repairs', 'created_by', 'INSERT')
     OR has_column_privilege('authenticated', 'public.device_repairs', 'updated_by', 'UPDATE')
     OR has_sequence_privilege('authenticated', 'public.device_repairs_repair_number_seq', 'USAGE')
     OR has_sequence_privilege('authenticated', 'public.device_repairs_repair_number_seq', 'SELECT')
     OR has_sequence_privilege('authenticated', 'public.device_repairs_repair_number_seq', 'UPDATE') THEN
    RAISE EXCEPTION 'Repair table or repair-number sequence grants are missing or unsafe';
  END IF;
END;
$postconditions$;

COMMENT ON TABLE public.device_repairs IS
  'One row per industrial-device repair event. date_sent is the reporting date; serial numbers may repeat.';
COMMENT ON COLUMN public.device_repairs.status IS
  'New records start sent. sent/in_repair have no date_received. received/returned_unrepaired require date_received. beyond_repair/cancelled close without requiring it. All closed statuses are terminal.';
COMMENT ON INDEX public.device_repairs_outstanding_idx IS
  'Outstanding repairs are sent or in_repair; beyond_repair and cancelled are closed outcomes.';

COMMIT;
