const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const root = path.resolve(__dirname, "..");
const logic = require(path.join(root, "js", "repair-tracking.js"));
const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
const source = fs.readFileSync(path.join(root, "js", "repair-tracking.js"), "utf8");

const repairs = [
  {
    id: "repair-a",
    repair_number: "REP-00000001",
    device_category: "vfd",
    manufacturer: "Acme",
    model_part_number: "V-1",
    serial_number: "SER-100",
    date_sent: "2025-12-30",
    date_received: "2026-01-03",
    status: "received",
    repair_cost: 125,
  },
  {
    id: "repair-b",
    repair_number: "REP-00000002",
    device_category: "Motor",
    manufacturer: "Other",
    model_part_number: "M-2",
    serial_number: "SER-100",
    date_sent: "2026-01-02",
    date_received: null,
    status: "in_repair",
    repair_cost: null,
  },
];

test("Repair Tracking uses the existing device_repairs schema and has a navigation section", () => {
  for (const column of [
    "device_category",
    "manufacturer",
    "model_part_number",
    "serial_number",
    "machine_production_line",
    "repair_company",
    "failure_description",
    "date_sent",
    "date_received",
    "repair_cost",
    "status",
    "notes",
  ]) {
    assert.match(html, new RegExp(`id="repair${column === "device_category" ? "Category" : ""}|${column}`));
  }
  assert.match(html, /data-tab="repairs"/);
  assert.match(html, /<section id="repairs"/);
  assert.match(source, /\.from\("device_repairs"\)/);
  assert.doesNotMatch(source, /\.from\("(?:inventory|products|stock_movements)"\)/);
  assert.doesNotMatch(source, /created_by\s*:/);
  assert.doesNotMatch(source, /updated_by\s*:/);
  const ids = new Set([...html.matchAll(/\bid="([^"]+)"/g)].map((match) => match[1]));
  for (const [, id] of source.matchAll(/\$\("([^"]+)"\)/g)) assert.ok(ids.has(id), id);
});

test("editing controls mirror database operational roles and hide actions for read-only roles", () => {
  assert.match(source, /\["owner", "admin", "manager", "supervisor", "user", "employee"\]\.includes\(profile\?\.role\)/);
  assert.match(source, /const actions = canEdit\(\)/);
  assert.match(source, /if \(!canEdit\(\)\) throw Error\("Your role has read-only repair access\."\)/);
  assert.match(source, /allowedStatuses\(repair\.status\)/);
});

test("search is case-insensitive and date bounds are inclusive on date_sent", () => {
  assert.deepEqual(
    logic.filterRepairs(repairs, { query: "ser-100", from: "2025-12-30", through: "2026-01-02" }),
    repairs,
  );
  assert.deepEqual(logic.filterRepairs(repairs, { from: "2026-01-03" }), []);
  assert.deepEqual(logic.filterRepairs(repairs, { query: "acme" }), [repairs[0]]);
});

test("annual totals and VFD counts use date_sent across year boundaries", () => {
  const stats = logic.summarizeRepairs(repairs);
  assert.deepEqual(stats.annual, [
    { year: "2026", total: 1, vfd: 0 },
    { year: "2025", total: 1, vfd: 1 },
  ]);
  assert.equal(stats.total, 2);
  assert.equal(stats.outstanding, 1);
  assert.equal(stats.completed, 1);
  assert.equal(stats.repairCosts, 125);
});

test("turnaround includes returned devices only and counts calendar days", () => {
  assert.equal(logic.turnaroundDays("2025-12-30", "2026-01-03"), 4);
  assert.equal(logic.summarizeRepairs(repairs).averageTurnaroundDays, 4);
  assert.equal(logic.turnaroundDays("2026-01-03", "2026-01-02"), null);
});

test("form validation enforces required fields, date consistency, and status lifecycle", () => {
  const valid = {
    device_category: "vfd",
    manufacturer: "Acme",
    model_part_number: "V-1",
    date_sent: "2026-01-02",
    date_received: null,
    repair_cost: "",
    status: "sent",
  };
  assert.equal(logic.validateRepairDraft(valid), true);
  assert.throws(() => logic.validateRepairDraft({ ...valid, date_sent: "" }), /date sent/i);
  assert.throws(
    () => logic.validateRepairDraft({ ...valid, date_received: "2026-01-01" }),
    /earlier than date sent/i,
  );
  assert.throws(
    () => logic.validateRepairDraft({ ...valid, status: "received" }, "in_repair"),
    /received date is required/i,
  );
  assert.throws(
    () =>
      logic.validateRepairDraft(
        { ...valid, status: "cancelled" },
        "received",
      ),
    /status transition is not allowed/i,
  );
  assert.equal(
    logic.validateRepairDraft(
      { ...valid, status: "received", date_received: "2026-01-04" },
      "in_repair",
    ),
    true,
  );
});
