const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const root = path.resolve(__dirname, "..");
const logic = require(path.join(root, "js", "repair-tracking.js"));
const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
const source = fs.readFileSync(path.join(root, "js", "repair-tracking.js"), "utf8");
const migration = fs.readFileSync(
  path.join(root, "supabase", "migrations", "20261105010000_repair_tracking_product_selection.sql"),
  "utf8",
);

const products = [
  { id: "1", part: "ATV320U15N4B", description: "Altivar drive", category: "Drives", subcategory: "VFD", manufacturer: "Schneider", supplier: "Acme" },
  { id: "2", part: "6ES7 214-1AG40", description: "PLC CPU", category: "PLC", subcategory: "", manufacturer: null, supplier: "Siemens Dist" },
  { id: "3", part: "ATV12", description: "Small drive", category: "Drives", subcategory: "VFD", manufacturer: "Schneider", supplier: "" },
];

test("product search matches part, description, manufacturer, and supplier case-insensitively", () => {
  assert.deepEqual(logic.searchProducts(products, "atv").map((p) => p.id), ["3", "1"]);
  assert.deepEqual(logic.searchProducts(products, "plc cpu").map((p) => p.id), ["2"]);
  assert.deepEqual(logic.searchProducts(products, "SCHNEIDER drive").map((p) => p.id).sort(), ["1", "3"]);
  assert.deepEqual(logic.searchProducts(products, "siemens dist").map((p) => p.id), ["2"]);
  assert.deepEqual(logic.searchProducts(products, "  "), []);
  assert.deepEqual(logic.searchProducts(products, "nomatch"), []);
});

test("duplicate detection trims and ignores case", () => {
  assert.equal(logic.findDuplicateProduct(products, "  atv12 ").id, "3");
  assert.equal(logic.findDuplicateProduct(products, "NEW-PART"), null);
  assert.equal(logic.findDuplicateProduct(products, "   "), null);
});

test("new product validation requires part, category, and description but not price", () => {
  const valid = { part: "X1", category: "Drives", subcategory: "", manufacturer: "", description: "Drive" };
  assert.equal(logic.validateNewProduct(valid), true);
  assert.throws(() => logic.validateNewProduct({ ...valid, part: " " }), /Part/);
  assert.throws(() => logic.validateNewProduct({ ...valid, category: "" }), /category/i);
  assert.throws(() => logic.validateNewProduct({ ...valid, description: "" }), /description/i);
  assert.throws(() => logic.validateNewProduct({ ...valid, part: "x".repeat(161) }), /160/);
});

test("selecting a product fills the repair form without overwriting typed values with blanks", () => {
  assert.deepEqual(logic.repairFieldsFromProduct(products[0], {}), {
    device_category: "Drives",
    manufacturer: "Schneider",
    model_part_number: "ATV320U15N4B",
  });
  assert.deepEqual(
    logic.repairFieldsFromProduct(products[1], { device_category: "vfd", manufacturer: "Typed Co" }),
    { device_category: "vfd", manufacturer: "Typed Co", model_part_number: "6ES7 214-1AG40" },
  );
});

test("UI offers Add New Product, keeps the repair form intact, and never touches inventory", () => {
  assert.match(html, /id="repairProductSearch"/);
  assert.match(source, /\+ Add New Product/);
  const panel = html.indexOf('id="repairProductPanel"');
  const formEnd = html.indexOf("</form", html.indexOf('id="repairForm"'));
  assert.ok(panel > formEnd, "product panel must sit outside the repair form");
  assert.match(source, /rpc\("create_product_for_repair"/);
  assert.doesNotMatch(source, /from\("(inventory|stock_movements|products)"\)/);
  assert.doesNotMatch(source, /rpc\("(adjust|receive|move)[^"]*"/);
  assert.match(source, /product_id: selectedProduct\?\.id \|\| null/);
});

test("repair cost never reads product price", () => {
  assert.doesNotMatch(source, /selectedProduct\??\.price|product\.price/);
  assert.match(source, /repair_cost: draft\.repair_cost === ""/);
});

test("migration adds manufacturer, snapshot columns, normalized uniqueness, and a locked-down RPC", () => {
  assert.match(migration, /ADD COLUMN manufacturer text/);
  assert.match(migration, /UNIQUE INDEX products_part_normalized_key[\s\S]*lower\(btrim\(part\)\)/);
  assert.match(migration, /product_id uuid REFERENCES public\.products\(id\) ON DELETE SET NULL/);
  for (const column of ["product_description", "product_category", "product_subcategory"])
    assert.match(migration, new RegExp(`ADD COLUMN[\\s\\S]*${column} text`));
  assert.match(migration, /GRANT INSERT \(product_id\) ON TABLE public\.device_repairs TO authenticated/);
  assert.doesNotMatch(migration, /GRANT (INSERT|UPDATE) \([^)]*product_(description|category|subcategory)/);
  assert.match(migration, /CREATE FUNCTION public\.create_product_for_repair[\s\S]*SECURITY DEFINER\s+SET search_path = ''/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.create_product_for_repair[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.create_product_for_repair[\s\S]*TO authenticated/);
  assert.match(migration, /is_account_approved\(\)/);
  assert.doesNotMatch(migration, /'viewer'\)/);
  assert.doesNotMatch(migration, /\bEXECUTE\s+(format|'|\$)/i);
});

test("migration touches no inventory objects and leaves the price column unchanged", () => {
  assert.doesNotMatch(migration, /INSERT INTO public\.(inventory|stock_movements)/);
  assert.doesNotMatch(migration, /ALTER TABLE public\.(inventory|stock_movements)/);
  assert.doesNotMatch(migration, /ALTER COLUMN price/);
  assert.match(migration, /INSERT INTO public\.products \(part, category, subcategory, description, manufacturer\)/);
});

test("guard fills the snapshot from the product on insert and freezes it afterwards", () => {
  assert.match(migration, /NEW\.product_description := chosen\.description/);
  assert.match(migration, /Product snapshot is immutable/);
  assert.match(migration, /NEW\.product_id IS NOT NULL/);
});
