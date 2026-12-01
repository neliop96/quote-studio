const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const root = path.resolve(__dirname, "..");
const read = (...parts) => fs.readFileSync(path.join(root, ...parts), "utf8").replace(/\r\n/g, "\n");
const foundation = read("supabase", "migrations", "20261105020000_inventory_2_foundation.sql");
const migration = read("supabase", "migrations", "20261116060000_inventory_2_bulk_safety.sql");

function destructiveSql(sql) {
  const statements = /\b(?:DROP\s+(?:TABLE|SCHEMA|FUNCTION|PROCEDURE|VIEW|MATERIALIZED\s+VIEW|INDEX|TRIGGER|TYPE|DATABASE|ROLE|POLICY|SEQUENCE)\b|TRUNCATE\s+(?:TABLE\s+)?(?:ONLY\s+)?(?:"[^"]+"|[a-z_][a-z_0-9$]*)|DELETE\s+FROM\b)/i;
  const withoutComments = sql.replace(
    /'(?:''|[^'])*'|--[^\r\n]*|\/\*[\s\S]*?\*\//g,
    (match) => match.startsWith("'") ? match : " ",
  );
  const directDynamicSql = /\bEXECUTE\s+(?:pg_catalog\.)?(?:format\s*\(\s*)?(?:E)?'((?:''|[^'])*)'/gi;
  for (const match of withoutComments.matchAll(directDynamicSql)) {
    if (statements.test(match[1].replace(/''/g, "'"))) return true;
  }
  const withoutStrings = withoutComments.replace(/(?:E)?'(?:''|[^'])*'/gi, "''");
  return statements.test(withoutStrings);
}

test("preflight fingerprints match each targeted Foundation function body", () => {
  const wanted = new Set([
    "quote_studio_inventory_private.apply_condition_movement",
    "quote_studio_inventory_private.record_stock_movement",
    "public.record_condition_stock_movement",
    "public.record_condition_stock_issue",
  ]);
  let count = 0;
  for (const match of foundation.matchAll(/CREATE (?:OR REPLACE )?FUNCTION ([\w.]+)\(([\s\S]*?)\)\s*RETURNS[\s\S]*?AS \$function\$([\s\S]*?)\$function\$;/g)) {
    if (!wanted.has(match[1])) continue;
    const hash = crypto.createHash("sha256").update(match[3]).digest("hex");
    assert.ok(migration.includes(hash), `${match[1]} ${hash}`);
    count++;
  }
  assert.equal(count, 5);
});

test("bulk safeguard is fail-closed and shares product locks with classification and serialized writes", () => {
  assert.match(migration, /tracking_mode IN \('bulk', 'serialized'\)/);
  assert.match(migration, /role IN \('owner', 'admin'\)/);
  assert.match(migration, /CREATE FUNCTION quote_studio_inventory_private\.require_bulk_product/);
  assert.match(migration, /PERFORM 1 FROM public\.products WHERE id = p_product AND active = true FOR UPDATE/g);
  assert.match(migration, /WHERE id = NEW\.product_id FOR UPDATE/);
  assert.match(migration, /BEFORE INSERT OR UPDATE OF product_id, serial_number ON public\.inventory_units/);
  assert.match(migration, /RENAME TO record_stock_movement_compat/);
  assert.match(migration, /Deferred inventory workflow is disabled/);
  assert.equal(destructiveSql(migration), false, "migration contains a destructive SQL statement");
  assert.match(migration, /BEGIN;[\s\S]*COMMIT;\s*$/);
  for (const marker of [
    "  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Login required'; END IF;",
    "  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Login required' USING ERRCODE = '42501'; END IF;",
    "  WHERE product_id = p_product AND condition = 'legacy_unclassified'\n  FOR UPDATE;",
  ]) {
    assert.equal(foundation.split(marker).length - 1, 1, marker);
  }
});

test("destructive SQL check distinguishes privilege strings from statements", () => {
  assert.equal(destructiveSql("SELECT has_table_privilege('authenticated', 'public.inventory', 'TRUNCATE');"), false);
  assert.equal(destructiveSql("-- DROP TABLE public.inventory;\nSELECT 'DELETE FROM inventory';"), false);
  for (const sql of [
    "DROP TABLE public.inventory;",
    "TRUNCATE public.inventory;",
    "TRUNCATE TABLE ONLY public.inventory;",
    "DELETE FROM public.inventory;",
    "SELECT '-- not a comment'; DELETE FROM public.inventory;",
    "DO $body$ BEGIN DELETE FROM public.inventory; END $body$;",
    "EXECUTE 'TRUNCATE TABLE public.inventory';",
    "EXECUTE format('DROP TABLE %I', 'inventory');",
  ]) assert.equal(destructiveSql(sql), true, sql);
});

test("rollback-safe SQL tests have no psql substitutions in dollar-quoted bodies", () => {
  for (const file of ["inventory-2-foundation.rollback-safe.integration.sql", "inventory-2-bulk-safety.rollback-safe.integration.sql"]) {
    const sql = read("tests", file);
    for (const match of sql.matchAll(/\$([A-Za-z_][A-Za-z_0-9]*)\$([\s\S]*?)\$\1\$/g))
      assert.doesNotMatch(match[2], /(?<!:):(?:'[A-Za-z_][A-Za-z_0-9]*'|[A-Za-z_][A-Za-z_0-9]*)/, `${file}: ${match[1]}`);
    assert.match(sql, /\bROLLBACK;\s*$/);
    assert.doesNotMatch(sql, /\bnextval\s*\(/i);
  }
});
