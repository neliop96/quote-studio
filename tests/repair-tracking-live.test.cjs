const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const root = path.resolve(__dirname, "..");
const read = (...parts) => fs.readFileSync(path.join(root, ...parts), "utf8").replace(/\r\n/g, "\n");
const phase1 = read("supabase", "live-release", "08_repair_tracking_phase1.sql");
const phase2 = read("supabase", "live-release", "09_repair_tracking_product_selection.sql");
const staging1 = read("supabase", "migrations", "20261104020000_repair_tracking_phase1.sql");
const staging2 = read("supabase", "migrations", "20261105010000_repair_tracking_product_selection.sql");
const profileRoleMigration = read("supabase", "migrations", "20261025234000_protect_profile_role_management.sql");
const packageSql = read("supabase", "live-release", "07_inventory_2_atomic_deploy.sql");
const deploymentPlan = read("supabase", "LIVE_DEPLOYMENT_PLAN.md");

function functionBody(sql, name) {
  const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const match = sql.match(new RegExp(
    `CREATE (?:OR REPLACE )?FUNCTION ${escaped}\\([\\s\\S]*?AS (\\$[A-Za-z_0-9]*\\$)([\\s\\S]*?)\\1;`,
    "i",
  ));
  assert.ok(match, `Missing function body: ${name}`);
  return match[2];
}

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

test("LIVE Phase 1 preserves the baseline repair model and adds approval defense in depth", () => {
  const guard = functionBody(phase1, "public.device_repairs_guard");
  assert.equal(sha256(guard), "274c9bbd895670b10493e6b99a1278bd75492c8022450af3c2ad5b382b8812f6");
  assert.match(guard, /PERFORM quote_studio_account_private\.require_account_approved\(\)/);
  assert.match(guard, /role IN \('owner', 'admin', 'manager', 'supervisor', 'user', 'employee'\)/);
  assert.match(phase1, /device_repairs_approved_account_gate[\s\S]*AS RESTRICTIVE FOR ALL TO authenticated/);
  assert.match(phase1, /device_repairs_insert_operational_roles/);
  assert.match(phase1, /device_repairs_update_operational_roles/);
  assert.match(phase1, /profile_role_write_guard[\s\S]*tgenabled = 'O'|t\.tgenabled = 'O'/);
  assert.match(phase1, /manage_profile\(uuid,text,text\)/);
  assert.match(phase1, /Only an owner may modify privileged profiles/);
  assert.match(phase1, /Repair table or repair-number sequence grants are missing or unsafe/);
  assert.doesNotMatch(phase1, /\bDROP\s+(?:TABLE|SCHEMA|FUNCTION|SEQUENCE)\b|\bCASCADE\b/i);
  assert.match(staging1, /STAGING ONLY/);
});

test("LIVE Phase 1 checks profile-role source fragments on the profile trigger only", () => {
  const selfRoleGuard = "NEW.id = actor_id AND NEW.role IS DISTINCT FROM OLD.role";
  const privilegedRoleGuard = "Only an owner may modify privileged profiles";
  const adminBlock = phase1.match(
    /WHERE p\.oid = pg_catalog\.to_regprocedure\('public\.is_admin\(\)'\)([\s\S]*?)\) OR NOT EXISTS \(/,
  );
  const profileGuardBlock = phase1.match(
    /WHERE p\.oid = pg_catalog\.to_regprocedure\('public\.profile_role_write_guard\(\)'\)([\s\S]*?)\) OR NOT EXISTS \(/,
  );

  assert.ok(adminBlock, "Missing public.is_admin() prerequisite block");
  assert.ok(profileGuardBlock, "Missing public.profile_role_write_guard() prerequisite block");
  assert.doesNotMatch(adminBlock[1], /p\.prosrc ILIKE '%(?:NEW\.id = actor_id AND NEW\.role IS DISTINCT FROM OLD\.role|Only an owner may modify privileged profiles)%'/);
  assert.match(profileGuardBlock[1], /p\.prosrc ILIKE '%NEW\.id = actor_id AND NEW\.role IS DISTINCT FROM OLD\.role%'/);
  assert.match(profileGuardBlock[1], /p\.prosrc ILIKE '%Only an owner may modify privileged profiles%'/);
  assert.match(profileRoleMigration, /IF NEW\.id = actor_id AND NEW\.role IS DISTINCT FROM OLD\.role THEN/);
  assert.match(profileRoleMigration, /Only an owner may modify privileged profiles/);
});

test("LIVE Phase 2 verifies the exact Phase 1 trigger before replacing it", () => {
  const phase1GuardHash = "274c9bbd895670b10493e6b99a1278bd75492c8022450af3c2ad5b382b8812f6";
  const phase2Guard = functionBody(phase2, "public.device_repairs_guard");
  assert.equal(phase2.split(phase1GuardHash).length - 1, 1);
  assert.match(phase2, new RegExp(`= '${phase1GuardHash}'`));
  assert.equal(sha256(phase2Guard), "3855570ed044812f3d724daef607dc732d807bc43b281c8160cf138bbc2ffcbc");
  assert.match(phase2Guard, /PERFORM quote_studio_account_private\.require_account_approved\(\)/);
  assert.match(phase2, /device_repairs_approved_account_gate/);
  assert.match(phase2, /t\.tgenabled = 'O'/);
  assert.match(phase2, /LOCK TABLE public\.products, public\.device_repairs IN SHARE ROW EXCLUSIVE MODE/);
  assert.match(phase2, /GROUP BY lower\(btrim\(part\)\) HAVING count\(\*\) > 1/);
  assert.match(phase2, /Unexpected enabled products trigger may add unreviewed SECURITY DEFINER side effects/);
  assert.match(staging2, /STAGING ONLY/);
});

test("LIVE product-creation SECURITY DEFINER RPC explicitly authorizes accounts and roles", () => {
  const rpc = functionBody(phase2, "public.create_product_for_repair");
  assert.equal(sha256(rpc), "b0e7ab6394552be3f478d63439bb4769fc79a824e795b7bc5fad10ab8413eca4");
  assert.match(rpc, /IF NOT quote_studio_account_private\.is_account_approved\(\) THEN/);
  assert.match(rpc, /role IN \('owner', 'admin', 'manager', 'supervisor', 'user', 'employee'\)/);
  assert.match(rpc, /INSERT INTO public\.products/);
  assert.doesNotMatch(rpc, /\b(?:inventory|stock_movements|inventory_condition_movements)\b/i);
  assert.match(phase2, /CREATE FUNCTION public\.create_product_for_repair/);
  assert.match(phase2, /GRANT EXECUTE ON FUNCTION public\.create_product_for_repair[\s\S]*TO authenticated/);
  assert.match(phase2, /a\.grantee = 0 AND a\.privilege_type = 'EXECUTE'/);
  assert.doesNotMatch(phase2, /has_function_privilege\('public'/i);
});

test("both LIVE prerequisites fail closed and keep independent transaction boundaries", () => {
  for (const sql of [phase1, phase2]) {
    assert.equal((sql.match(/^\s*BEGIN;\s*$/gim) || []).length, 1);
    assert.equal((sql.match(/^\s*COMMIT;\s*$/gim) || []).length, 1);
    assert.equal((sql.match(/^\s*ROLLBACK;\s*$/gim) || []).length, 0);
    assert.match(sql, /current_user <> 'postgres'/);
    assert.match(sql, /server_version_num.*170000/);
    assert.match(sql, /REVOKE ALL ON FUNCTION public\.device_repairs_guard/);
  }
  assert.match(phase1, /LIVE account authorization definitions or grants differ/);
  assert.match(phase1, /LIVE profile role-management protections differ/);
  assert.match(phase2, /LIVE Phase 1 guard, approval policy, or administrator authorization differs/);
  assert.match(phase2, /products ownership, RLS, or required columns differ/);
  assert.match(deploymentPlan, /Phase 1 and Phase 2 are independent, forward-only transactions/);
  assert.match(deploymentPlan, /After a phase commits[\s\S]*Recovery then requires a separately reviewed forward corrective/);
});

test("repair prerequisites precede but remain outside the Inventory 2.0 atomic package", () => {
  assert.doesNotMatch(packageSql, /BEGIN COMPONENT: LIVE Repair Tracking/);
  assert.match(packageSql, /08_repair_tracking_phase1\.sql/);
  assert.match(packageSql, /09_repair_tracking_product_selection\.sql/);
  assert.match(deploymentPlan, /08_repair_tracking_phase1\.sql/);
  assert.match(deploymentPlan, /09_repair_tracking_product_selection\.sql/);
  assert.match(deploymentPlan, /PostgreSQL 17\/Supabase-compatible isolated test gate/);
  assert.match(deploymentPlan, /actual Supabase RPC[\s\S]*identity/);
  assert.match(deploymentPlan, /NO-GO/);
});
