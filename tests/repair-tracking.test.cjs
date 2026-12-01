const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const root = path.resolve(__dirname, "..");
const migrationPath = path.join(
  root,
  "supabase",
  "migrations",
  "20261104020000_repair_tracking_phase1.sql",
);
const migration = fs.readFileSync(migrationPath, "utf8");
const integrationSql = fs.readFileSync(
  path.join(__dirname, "repair-tracking.integration.sql"),
  "utf8",
);

test("one device_repairs row records a repair event with required and optional fields", () => {
  assert.match(migration, /CREATE TABLE public\.device_repairs/);
  for (const column of [
    "id uuid PRIMARY KEY",
    "repair_number text NOT NULL UNIQUE",
    "device_category text NOT NULL",
    "manufacturer text NOT NULL",
    "model_part_number text NOT NULL",
    "serial_number text",
    "machine_production_line text",
    "date_sent date NOT NULL",
    "date_received date",
    "repair_company text",
    "failure_description text",
    "repair_cost numeric",
    "notes text",
    "created_by uuid NOT NULL",
    "updated_by uuid NOT NULL",
    "created_at timestamptz NOT NULL",
    "updated_at timestamptz NOT NULL",
  ]) {
    assert.ok(migration.includes(column), `Missing or incorrect field: ${column}`);
  }
  assert.match(migration, /CREATE SEQUENCE public\.device_repairs_repair_number_seq/);
  assert.match(migration, /'REP-' \|\| lpad\(nextval\(/);
  assert.doesNotMatch(migration, /CREATE TABLE public\.vfd_repair_reports/);
  assert.doesNotMatch(migration, /CREATE TABLE public\.repair_records/);
});

test("date and lifecycle rules allow repeat devices and keep closed statuses consistent", () => {
  assert.match(migration, /CHECK \(date_received IS NULL OR date_received >= date_sent\)/);
  assert.match(migration, /status NOT IN \('received', 'returned_unrepaired'\) OR date_received IS NOT NULL/);
  assert.match(migration, /status NOT IN \('sent', 'in_repair'\) OR date_received IS NULL/);
  assert.match(migration, /OLD\.status IN \('received', 'returned_unrepaired', 'beyond_repair', 'cancelled'\)/);
  assert.match(migration, /NEW\.status IS DISTINCT FROM OLD\.status/);
  assert.doesNotMatch(migration, /UNIQUE\s*\(\s*serial_number\s*\)/i);
  assert.match(integrationSql, /missing date_sent/);
  assert.match(integrationSql, /received status without date_received/);
  assert.match(integrationSql, /same serial number/);
  assert.match(integrationSql, /beyond_repair/);
  assert.match(integrationSql, /cancelled/);
});

test("reporting is based on date_sent and indexed for categories, manufacturers, and outstanding work", () => {
  assert.match(migration, /device_repairs_date_sent_idx\s+ON public\.device_repairs\(date_sent\)/);
  assert.match(migration, /device_repairs_category_date_sent_idx\s+ON public\.device_repairs\(device_category, date_sent\)/);
  assert.match(migration, /device_repairs_manufacturer_date_sent_idx\s+ON public\.device_repairs\(manufacturer, date_sent\)/);
  assert.match(migration, /device_repairs_outstanding_idx[\s\S]*WHERE status IN \('sent', 'in_repair'\)/);
  assert.match(integrationSql, /Annual counts use date_sent/);
  assert.match(integrationSql, /device_category = 'vfd'/);
  assert.match(integrationSql, /December-to-January range is inclusive/);
  assert.match(integrationSql, /Average turnaround includes returned devices only/);
  assert.match(integrationSql, /Repair cost total/);
});

test("approved operational roles can edit without audit forgery, while viewers cannot", () => {
  assert.match(migration, /profile\.role IN \('owner', 'admin', 'manager', 'supervisor', 'user', 'employee'\)/);
  assert.match(migration, /NEW\.created_by := actor_id/);
  assert.match(migration, /NEW\.updated_by := actor_id/);
  assert.match(migration, /NEW\.created_at := statement_timestamp\(\)/);
  assert.match(migration, /NEW\.updated_at := statement_timestamp\(\)/);
  assert.match(migration, /NEW\.device_category := lower\(trim\(NEW\.device_category\)\)/);
  assert.match(migration, /GRANT SELECT ON TABLE public\.device_repairs TO authenticated/);
  assert.match(migration, /GRANT UPDATE \([\s\S]*status\s*\) ON TABLE public\.device_repairs TO authenticated/);
  assert.match(migration, /device_repairs_approved_account_gate[\s\S]*AS RESTRICTIVE FOR ALL TO authenticated/);
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /device_repairs_update_operational_roles[\s\S]*USING \([\s\S]*role IN \('manager', 'supervisor', 'user', 'employee'\)/);
  assert.match(migration, /REVOKE ALL PRIVILEGES ON TABLE public\.device_repairs/);
  assert.match(migration, /Repair number and creation metadata cannot be supplied by clients|Repair identity, sent date, and creation metadata are immutable/);
  assert.match(integrationSql, /unapproved account cannot read records/);
  assert.match(integrationSql, /viewer cannot edit/);
  assert.match(integrationSql, /Cross-user employee edit/);
  assert.match(integrationSql, /updated_by forgery/);
});

test("privilege postconditions use valid single-privilege checks", () => {
  assert.doesNotMatch(
    migration,
    /has_(?:table|sequence)_privilege\(\s*'[^']+'\s*,\s*'[^']+'\s*,\s*'[^']*,[^']*'/i,
  );
  assert.match(
    migration,
    /has_table_privilege\('anon', 'public\.device_repairs', 'TRUNCATE'\)/,
  );
  assert.match(
    migration,
    /has_sequence_privilege\('service_role', 'public\.device_repairs_repair_number_seq', 'USAGE'\)/,
  );
});

test("repair tracking has no Inventory dependency or VFD-specific diagnostic table", () => {
  assert.doesNotMatch(migration, /\bpublic\.(?:inventory|products|stock_movements)\b/i);
  assert.doesNotMatch(migration, /\b(?:fault_codes|input_voltage|output_voltage|run_test_result)\b/i);
});

test("PostgreSQL integration test only connects to local Supabase and executes the fixture", () => {
  const integrationTest = fs.readFileSync(
    path.join(__dirname, "repair-tracking.integration.test.cjs"),
    "utf8",
  );
  assert.match(integrationTest, /LOCAL_SUPABASE_DB_URL/);
  assert.match(integrationTest, /127\.0\.0\.1/);
  assert.match(integrationTest, /connection\.port, "54322"/);
  assert.match(integrationTest, /PGSSLMODE: "disable"/);
  assert.match(integrationTest, /repair-tracking\.integration\.sql/);
});
