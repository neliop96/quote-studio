const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const root = path.resolve(__dirname, "..");
const read = (...parts) => fs.readFileSync(path.join(root, ...parts), "utf8").replace(/\r\n/g, "\n");
const packager = require("../scripts/package-live-inventory2-deployment.cjs");
const artifact = read("supabase", "live-release", "07_inventory_2_atomic_deploy.sql");
const bridge = read("supabase", "live-release", "06_inventory_2_function_compatibility.sql");
const foundation = read("supabase", "migrations", "20261105020000_inventory_2_foundation.sql");
const hotfix = read("supabase", "migrations", "20261105021000_fix_inventory_private_helper_overload.sql");
const bulkSafety = read("supabase", "migrations", "20261116060000_inventory_2_bulk_safety.sql");

const functionBodyHash = (sql, signature) =>
  crypto.createHash("sha256").update(packager.functionBody(sql, signature)).digest("hex");

test("LIVE package is generated from the exact four reviewed components in dependency order", () => {
  assert.equal(artifact, packager.build());
  for (const [file, label] of [
    ["supabase/live-release/06_inventory_2_function_compatibility.sql", "LIVE compatibility bridge"],
    ["supabase/migrations/20261105020000_inventory_2_foundation.sql", "Inventory 2.0 Foundation"],
    ["supabase/migrations/20261105021000_fix_inventory_private_helper_overload.sql", "Private helper caller hotfix"],
    ["supabase/migrations/20261116060000_inventory_2_bulk_safety.sql", "Inventory 2.0 bulk safety"],
  ]) {
    assert.ok(artifact.indexOf(`BEGIN COMPONENT: ${label} (${file})`)
      < artifact.indexOf("Final in-transaction assertions"));
  }
  assert.ok(artifact.indexOf("BEGIN COMPONENT: LIVE compatibility bridge")
    < artifact.indexOf("BEGIN COMPONENT: Inventory 2.0 Foundation"));
  assert.ok(artifact.indexOf("BEGIN COMPONENT: Inventory 2.0 Foundation")
    < artifact.indexOf("BEGIN COMPONENT: Private helper caller hotfix"));
  assert.ok(artifact.indexOf("BEGIN COMPONENT: Private helper caller hotfix")
    < artifact.indexOf("BEGIN COMPONENT: Inventory 2.0 bulk safety"));
  for (const sql of [bridge, foundation, hotfix, bulkSafety]) {
    const body = packager.stripEnvelope(sql, "component");
    assert.ok(artifact.includes(body), "component statements/assertions were not preserved");
  }
});

test("bridge pins inspected LIVE definitions without adding them as hotfix inputs", () => {
  const { expected } = packager;
  assert.equal(functionBodyHash(bridge, "public.record_stock_movement"), expected.bridgeStockOutput);
  assert.equal(functionBodyHash(bridge, "public.submit_shift_report"), expected.bridgeShiftOutput);
  assert.ok(bridge.includes(expected.bridgeStockInput));
  assert.ok(bridge.includes(expected.bridgeShiftInput));
  assert.ok(hotfix.includes(expected.bridgeStockOutput));
  assert.ok(hotfix.includes(expected.bridgeShiftOutput));
  assert.ok(hotfix.includes(expected.hotfixStockOutput));
  assert.ok(hotfix.includes(expected.hotfixShiftOutput));
  assert.ok(!hotfix.includes(expected.bridgeStockInput));
  assert.ok(!hotfix.includes(expected.bridgeShiftInput));
});

test("packager rejects drift from any pinned LIVE or migration fingerprint", () => {
  const parts = [bridge, foundation, hotfix, bulkSafety].map((sql) => ({ sql }));
  assert.doesNotThrow(() => packager.validateFingerprints(parts));
  assert.throws(
    () => packager.validateFingerprints([
      { sql: bridge.replace(packager.expected.bridgeStockInput, "0".repeat(64)) },
      ...parts.slice(1),
    ]),
    /LIVE bridge fingerprints differ/,
  );
  assert.throws(
    () => packager.validateFingerprints([
      parts[0],
      parts[1],
      { sql: hotfix.replace(
        packager.expected.bridgeStockOutput,
        packager.expected.bridgeStockInput,
      ) },
      parts[3],
    ]),
    /Caller hotfix no longer accepts/,
  );
});

test("canonical wrappers preserve approval, role, ownership and exact overload call guards", () => {
  assert.match(bridge, /PERFORM quote_studio_account_private\.require_account_approved\(\)/);
  assert.match(bridge, /role IN \('owner', 'admin', 'manager'\)/);
  assert.match(bridge, /role in \('owner', 'admin', 'manager', 'supervisor', 'user', 'employee'\)/);
  assert.match(bridge, /v_report\.created_by is distinct from auth\.uid\(\)/);
  assert.match(hotfix, /quote_studio_inventory_private\[.\]record_stock_movement/);
  assert.match(hotfix, /NULL::uuid/);
  assert.match(artifact, /NULL::uuid/);
  assert.match(artifact, /record_stock_movement_compat/);
  assert.match(artifact, /Final helper overload resolution is not unambiguous/);
});

test("single-transaction packaging retains strict helper fingerprints and postflight checks", () => {
  const { expected } = packager;
  assert.equal((artifact.match(/^\s*BEGIN;\s*$/gim) || []).length, 1);
  assert.equal((artifact.match(/^\s*COMMIT;\s*$/gim) || []).length, 1);
  assert.equal((artifact.match(/^\s*ROLLBACK;\s*$/gim) || []).length, 0);
  assert.match(artifact, /SET LOCAL quote_studio\.inventory2_atomic_deploy = 'on'/);
  assert.match(artifact, /IF current_setting\('quote_studio\.inventory2_atomic_deploy', true\)/);
  assert.match(artifact, /legacy inventory requires reconciliation before stock movement/i);
  assert.match(artifact, /Final public caller fingerprints, security, or grants differ/);
  assert.match(artifact, /Final private helper fingerprints, security, or grants differ/);
  assert.ok(artifact.includes(expected.hotfixStockOutput));
  assert.ok(artifact.includes(expected.hotfixShiftOutput));
  assert.ok(artifact.includes(expected.bulkHelper));
  assert.ok(artifact.includes(expected.legacyHelper));
  assert.match(artifact, /pg_catalog\.replace\(p\.prosrc, E'\\r\\n', E'\\n'\)/);
});

test("package requires the reviewed LIVE repair prerequisites and excludes repair migrations", () => {
  assert.match(artifact, /Excludes the LIVE repair prerequisites/);
  assert.match(artifact, /08_repair_tracking_phase1\.sql/);
  assert.match(artifact, /09_repair_tracking_product_selection\.sql/);
  assert.doesNotMatch(artifact, /20261104020000_repair_tracking_phase1|20261105010000_repair_tracking_product_selection/);
  assert.doesNotMatch(artifact, /live-release\/08_repair_tracking_phase1|live-release\/09_repair_tracking_product_selection/);
  assert.match(foundation, /to_regclass\('public\.device_repairs'\) IS NULL/);
  assert.match(bulkSafety, /Resolve pending repair inspections before restricting deferred workflows/);
});
