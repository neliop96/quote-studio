const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const migration = fs.readFileSync(
  path.join(root, "supabase", "migrations", "20261105020000_inventory_2_foundation.sql"),
  "utf8",
);

test("Inventory 2.0 foundation creates the additive condition and physical-unit model", () => {
  for (const table of [
    "inventory_condition_balances",
    "inventory_condition_movements",
    "inventory_repair_returns",
    "inventory_units",
    "inventory_issue_destinations",
    "inventory_installations",
  ]) {
    assert.match(migration, new RegExp(`CREATE TABLE public\\.${table}`));
  }
  assert.match(migration, /condition IN \('new', 'refurbished', 'inspection_hold', 'legacy_unclassified'\)/);
  assert.match(migration, /UNIQUE INDEX inventory_units_product_serial_key/);
  assert.match(migration, /CREATE UNIQUE INDEX inventory_installations_active_unit_key/);
  assert.match(migration, /repair_id uuid NOT NULL UNIQUE REFERENCES public\.device_repairs/);
  assert.match(migration, /destination_type IN \('customer', 'project', 'equipment', 'production_line', 'location'\)/);
});

test("legacy inventory is preserved as unclassified and cannot be silently valued as zero", () => {
  assert.match(migration, /'legacy_unclassified'/);
  assert.match(migration, /CASE WHEN qty = 0 OR avg_cost > 0 THEN avg_cost ELSE NULL END/);
  assert.match(migration, /CASE WHEN qty = 0 OR avg_cost > 0 THEN 'verified' ELSE 'unknown' END/);
  assert.match(migration, /Legacy stock cost basis requires reconciliation before receiving/);
  assert.match(migration, /Compatibility wrapper: old inventory operations remain legacy_unclassified/);
});

test("condition movement and repair workflows are server-authorized and idempotent", () => {
  assert.match(migration, /CREATE (?:OR REPLACE )?FUNCTION public\.record_condition_stock_movement/);
  assert.match(migration, /CREATE FUNCTION public\.transfer_condition_stock/);
  assert.match(migration, /CREATE FUNCTION public\.record_serialized_condition_receipt/);
  assert.match(migration, /CREATE FUNCTION public\.record_serialized_condition_issue/);
  assert.match(migration, /CREATE FUNCTION public\.record_condition_stock_issue/);
  assert.match(migration, /CREATE FUNCTION public\.receive_repair_inventory/);
  assert.match(migration, /CREATE FUNCTION public\.set_repair_inventory_inspection/);
  assert.match(migration, /WHERE id = p_repair FOR UPDATE/);
  assert.match(migration, /IF FOUND THEN[\s\S]{0,300}idempotent', true/);
  assert.match(migration, /role IN \('owner', 'admin', 'manager'\)/);
  assert.match(migration, /REVOKE ALL ON TABLE public\.inventory_condition_balances/);
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
  assert.doesNotMatch(migration, /GRANT (?:INSERT|UPDATE|DELETE).*inventory_condition/);
});

test("the migration does not rewrite existing inventory or movement history", () => {
  assert.doesNotMatch(migration, /DELETE\s+FROM\s+public\.(?:inventory|stock_movements)/i);
  assert.doesNotMatch(migration, /TRUNCATE\s+public\.(?:inventory|stock_movements)/i);
  assert.match(migration, /INSERT INTO public\.inventory_condition_balances/);
  assert.match(migration, /stock_movement_id uuid UNIQUE REFERENCES public\.stock_movements/);
});
