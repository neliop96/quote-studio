const assert = require("node:assert/strict");
const path = require("node:path");
const test = require("node:test");

const selection = require(path.join(__dirname, "..", "js", "product-selection.js"));

const products = [
  {
    id: "1",
    part: "ATV320",
    description: "Variable frequency drive",
    manufacturer: "Schneider",
    supplier: "Distributor A",
    category: "Drives",
    subcategory: "VFD",
  },
  {
    id: "2",
    part: "6ES7",
    description: "PLC CPU",
    manufacturer: "Siemens",
    supplier: "Zeta Supply",
    category: "Controls",
    subcategory: "PLC",
  },
];

test("shared product search covers every required field", () => {
  assert.deepEqual(selection.searchProducts(products, "schneider").map((p) => p.id), ["1"]);
  assert.deepEqual(selection.searchProducts(products, "zeta supply").map((p) => p.id), ["2"]);
  assert.deepEqual(selection.searchProducts(products, "controls plc").map((p) => p.id), ["2"]);
});

test("shared category and subcategory values stay consistent", () => {
  assert.deepEqual(selection.categories(products), ["Controls", "Drives"]);
  assert.deepEqual(selection.subcategories(products, "Drives"), ["VFD"]);
  assert.deepEqual(
    selection.filterProducts(products, { category: "Controls", subcategory: "PLC" }).map((p) => p.id),
    ["2"],
  );
});
