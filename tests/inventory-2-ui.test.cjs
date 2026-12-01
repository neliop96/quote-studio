const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const root = path.resolve(__dirname, "..");
const source = fs.readFileSync(path.join(root, "js", "inventory.js"), "utf8")
  .split('      if (SUPABASE_URL.includes("YOUR_"))')[0];
const core = fs.readFileSync(path.join(root, "js", "core.js"), "utf8");
const foundation = fs.readFileSync(
  path.join(root, "supabase", "migrations", "20261105020000_inventory_2_foundation.sql"), "utf8",
);

function fixture() {
  const elements = new Map();
  const calls = [];
  const errors = [];
  const $ = (id) => {
    if (!elements.has(id)) elements.set(id, {
      value: "", innerHTML: "", textContent: "", disabled: false,
      classList: { toggle() {} },
    });
    return elements.get(id);
  };
  const state = {
    $, inventory2Enabled: true, products: [{ id: "p", part: "Part" }],
    inventory: [{ product_id: "p", qty: 2, avg_cost: 3, reorder_level: 1 }],
    conditionBalances: [
      { product_id: "p", condition: "legacy_unclassified", qty: 2, avg_cost: 3, cost_status: "verified" },
      { product_id: "p", condition: "new", qty: 2, avg_cost: 5, cost_status: "verified", products: { part: "Part" } },
      { product_id: "p", condition: "refurbished", qty: 1, avg_cost: null, cost_status: "mixed", products: { part: "Part" } },
    ],
    conditionMovements: [], productTracking: [{ product_id: "p", tracking_mode: "bulk" }],
    conditionInventoryError: "", movements: [], movementActors: {},
    user: { id: "user" }, profile: { role: "manager" }, serialRows: [], permitted: true,
    canManuallyChangeInventory: () => state.permitted, isAdminRole: () => false,
    ProductSelection: { searchProducts: (products) => products },
    esc: (value) => String(value ?? ""), money: (value) => `$${Number(value).toFixed(2)}`,
    checked: ({ data, error }) => { if (error) throw error; return data; },
    safe: async (fn) => { try { await fn(); } catch (error) { errors.push(error.message); } },
    notify() {},
    db: {
      from: () => {
        const query = { select: () => query, eq: () => query, not: () => query,
          limit: async () => ({ data: state.serialRows }) };
        return query;
      },
      rpc: async (name, args) => { calls.push({ name, args }); return { data: {} }; },
    },
  };
  $("inventoryStatusFilter").value = "all";
  $("movementArchiveFilter").value = "all";
  $("conditionProduct").value = "p";
  $("stockCondition").value = "new";
  $("conditionQty").value = "2";
  $("conditionCost").value = "4.25";
  $("conditionType").value = "receive";
  const initialBalances = state.conditionBalances;
  const initialHistory = state.conditionMovements;
  const initialTracking = state.productTracking;
  state.refresh = async () => {
    state.conditionBalances = initialBalances;
    state.conditionMovements = initialHistory;
    state.productTracking = initialTracking;
    state.conditionInventoryError = "";
  };
  const context = vm.createContext(state);
  vm.runInContext(source, context);
  return { $, state, calls, errors, render: () => vm.runInContext("renderInventory()", context) };
}

test("separates condition value and suppresses unknown and mismatched legacy totals", () => {
  const f = fixture();
  f.render();
  assert.equal(f.$("stockUnits").textContent, 2);
  assert.equal(f.$("stockValue").textContent, "$6.00");
  assert.match(f.$("conditionStockTotals").textContent, /New: 2 units, value \$10\.00/);
  assert.match(f.$("conditionStockTotals").textContent, /Refurbished: 1 units, value Unavailable/);
  f.state.conditionBalances[0].qty = 0;
  f.render();
  assert.equal(f.$("stockUnits").textContent, "Unavailable");
  assert.equal(f.$("stockValue").textContent, "Unavailable");
  assert.match(f.$("stockRows").innerHTML, /Unavailable/);
  assert.match(f.$("legacyInventoryWarning").textContent, /do not match/);
  f.state.conditionBalances = null;
  f.render();
  assert.equal(f.$("stockUnits").textContent, "Unavailable");
  assert.equal(f.$("recordConditionStock").disabled, true);
});

test("condition RPCs use Foundation arguments and reject serialized products and unauthorized users", async () => {
  const f = fixture();
  f.render();
  await f.$("recordConditionStock").onclick();
  assert.equal(f.calls[0].name, "record_condition_stock_movement");
  assert.equal(f.calls[0].args.p_cost, 4.25);
  assert.equal(f.calls[0].args.p_cost_status, "verified");
  assert.equal(f.calls[0].args.p_type, "receive");
  f.$("conditionType").value = "issue";
  await f.$("recordConditionStock").onclick();
  assert.equal(f.calls[1].name, "record_condition_stock_issue");
  assert.equal(f.calls[1].args.p_condition, "new");
  assert.equal(f.calls[1].args.p_quantity, 2);
  f.state.serialRows = [{ id: "unit" }];
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /serialized units/);
  f.state.permitted = false;
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /permission required/);
  assert.equal(f.calls.length, 2);
});

test("unclassified and serialized products cannot use bulk condition operations", async () => {
  const f = fixture();
  f.state.productTracking = [];
  f.render();
  assert.match(f.$("conditionTrackingStatus").textContent, /unclassified/);
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /classify this product as bulk/);
  f.state.productTracking = [{ product_id: "p", tracking_mode: "serialized" }];
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /classify this product as bulk/);
  assert.equal(f.calls.length, 0);
});

test("a successful transaction followed by a failed refresh is not presented as retryable", async () => {
  const f = fixture();
  f.state.refresh = async () => { throw Error("offline"); };
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /Transaction saved.*Do not retry/);
  assert.equal(f.state.conditionBalances, null);
  assert.equal(f.$("recordConditionStock").disabled, true);
});

test("an unconfirmed transaction invalidates the displayed snapshot", async () => {
  const f = fixture();
  f.state.db.rpc = async () => ({ error: Error("connection lost") });
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /not confirmed.*Check stock and history before retrying/);
  assert.equal(f.state.conditionBalances, null);
  assert.equal(f.$("stockUnits").textContent, "Unavailable");
  assert.equal(f.$("recordConditionStock").disabled, true);
});

test("insufficient stock rejection refreshes balances and history before re-enabling controls", async () => {
  const f = fixture();
  f.$("conditionType").value = "issue";
  f.$("conditionQty").value = "10";
  let reloads = 0;
  f.state.db.rpc = async (name, args) => {
    f.calls.push({ name, args });
    return { error: { code: "22023", message: "Insufficient condition stock" } };
  };
  f.state.refresh = async () => {
    reloads++;
    assert.equal(f.state.conditionBalances, null);
    assert.equal(f.$("recordConditionStock").disabled, true);
    f.state.conditionBalances = [{ product_id: "p", condition: "new", qty: 5, avg_cost: 13,
      cost_status: "verified", products: { part: "Part" } }];
    f.state.conditionMovements = [{ created_at: "2026-01-01T00:00:00Z", condition: "new",
      movement_type: "receive", delta: 5, qty_after: 5, cost_status: "verified",
      reference: "receipt", actor: "user", products: { part: "Part" } }];
    f.state.productTracking = [{ product_id: "p", tracking_mode: "bulk" }];
    f.state.conditionInventoryError = "";
  };
  await f.$("recordConditionStock").onclick();
  assert.equal(reloads, 1);
  assert.equal(f.calls.length, 1);
  assert.match(f.errors.pop(), /Insufficient condition stock.*rejected.*refreshed/);
  assert.match(f.$("conditionStockRows").innerHTML, /Part.*New.*5.*\$13\.00.*\$65\.00/);
  assert.match(f.$("conditionMovementRows").innerHTML, /receipt/);
  assert.match(f.$("conditionTrackingStatus").textContent, /bulk/);
  assert.equal(f.$("recordConditionStock").disabled, false);
});

test("known validation errors reload but failed or incomplete reloads block inventory writes", async () => {
  for (const refresh of [
    async () => { throw Error("offline"); },
    async (f) => { f.state.conditionInventoryError = "permission denied"; },
  ]) {
    const f = fixture();
    f.state.db.rpc = async () => ({ error: { code: "22023", message: "Verified receipt cost required" } });
    f.state.refresh = () => refresh(f);
    await f.$("recordConditionStock").onclick();
    assert.match(f.errors.pop(), /Verified receipt cost required.*refresh failed.*unverified/i);
    assert.equal(f.state.conditionBalances, null);
    assert.equal(f.state.conditionMovements, null);
    assert.equal(f.state.productTracking, null);
    assert.match(f.$("conditionInventoryError").textContent, /unverified/i);
    assert.equal(f.$("recordConditionStock").disabled, true);
    assert.equal(f.$("recordStock").disabled, true);
    assert.equal(f.$("saveConditionTracking").disabled, true);
    await f.$("recordStock").onclick();
    assert.match(f.errors.pop(), /unverified/);
  }
});

test("an unknown response is not mistaken for a confirmed validation rejection", async () => {
  const f = fixture();
  let reloads = 0;
  f.state.refresh = async () => { reloads++; };
  f.state.db.rpc = async () => ({ error: { code: "22023", message: "Unexpected database failure" } });
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /not confirmed.*Check stock and history before retrying/);
  assert.equal(reloads, 0);
  assert.equal(f.state.conditionBalances, null);
});

test("duplicate submissions are blocked during mutation and rejection reload", async () => {
  const f = fixture();
  let finishRpc;
  let finishReload;
  const rpcWait = new Promise((resolve) => { finishRpc = resolve; });
  const reloadWait = new Promise((resolve) => { finishReload = resolve; });
  const snapshot = {
    balances: f.state.conditionBalances,
    history: f.state.conditionMovements,
    tracking: f.state.productTracking,
  };
  f.state.db.rpc = async (name, args) => { f.calls.push({ name, args }); return rpcWait; };
  f.state.refresh = async () => {
    await reloadWait;
    f.state.conditionBalances = snapshot.balances;
    f.state.conditionMovements = snapshot.history;
    f.state.productTracking = snapshot.tracking;
    f.state.conditionInventoryError = "";
  };
  const first = f.$("recordConditionStock").onclick();
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(f.$("recordConditionStock").disabled, true);
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /already in progress/);
  finishRpc({ error: { code: "22023", message: "Insufficient condition stock" } });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(f.$("recordConditionStock").disabled, true);
  await f.$("recordConditionStock").onclick();
  assert.match(f.errors.pop(), /unavailable|already in progress/);
  assert.equal(f.calls.length, 1);
  finishReload();
  await first;
  assert.match(f.errors.pop(), /rejected.*refreshed/);
  assert.equal(f.$("recordConditionStock").disabled, false);
});

test("frontend RPC and query contracts match Foundation definitions", () => {
  assert.match(core, /SUPABASE_CONFIG\.projectRef === "bzejwackkozoqqrxfnrz"/);
  for (const table of ["inventory_condition_balances", "inventory_condition_movements", "inventory_units"]) {
    assert.match(foundation, new RegExp(`CREATE TABLE public\\.${table} \\(`));
    assert.match(core + source, new RegExp(`\\.from\\("${table}"\\)`));
  }
  assert.match(foundation, /CREATE OR REPLACE FUNCTION public\.record_condition_stock_movement\(\s*p_product uuid,\s*p_condition text,\s*p_type text,\s*p_quantity integer,\s*p_cost numeric DEFAULT NULL,\s*p_cost_status text DEFAULT 'verified',\s*p_reference text DEFAULT '',\s*p_notes text DEFAULT ''\s*\)\s*RETURNS jsonb/);
  assert.match(foundation, /CREATE FUNCTION public\.record_condition_stock_issue\(\s*p_product uuid,\s*p_condition text,\s*p_quantity integer,\s*p_reference text DEFAULT '',\s*p_notes text DEFAULT ''/);
  assert.match(foundation, /CREATE FUNCTION public\.record_condition_stock_issue\([\s\S]*?\)\s*RETURNS jsonb/);
  assert.match(source, /db\.rpc\("record_condition_stock_movement",\s*\{\s*\.\.\.args, p_type: "receive", p_cost: cost, p_cost_status: "verified"/);
  assert.match(source, /db\.rpc\("record_condition_stock_issue", args\)/);
});
