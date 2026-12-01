const fs = require("node:fs");
const path = require("node:path");

const root = path.resolve(__dirname, "..");
const outputPath = path.join(root, "supabase", "live-release", "07_inventory_2_atomic_deploy.sql");
const sources = [
  ["supabase/live-release/06_inventory_2_function_compatibility.sql", "LIVE compatibility bridge"],
  ["supabase/migrations/20261105020000_inventory_2_foundation.sql", "Inventory 2.0 Foundation"],
  ["supabase/migrations/20261105021000_fix_inventory_private_helper_overload.sql", "Private helper caller hotfix"],
  ["supabase/migrations/20261116060000_inventory_2_bulk_safety.sql", "Inventory 2.0 bulk safety"],
];

const expected = {
  bridgeStockInput: "b1305be6addcf3cf47239c58d36dfcf75b16f261eb241892404b17a699f58c7a",
  bridgeShiftInput: "128fd2d55c393fa7ff3f1673830d84b1e95b9aa78845679c35956cd37488389e",
  bridgeStockOutput: "a223ec93b9a046b7e1ae59092cf1e07374631e2b69101bbde35ae074bec69da4",
  bridgeShiftOutput: "0b7aa4aff1fcc4304ecd8600644e5c3fb2be98e58e641457571255009dc023d6",
  hotfixStockOutput: "18dc66cb2dad07bbdf7c2f9e6bb3f26536cf2546e312e91afd8375a05983f945",
  hotfixShiftOutput: "1affe2e97ffb9c910bc6c74beb9d88b22fb6a56c2de156d5ead55ef3aa2cf843",
  legacyHelper: "3bf360ace1cd1e3369543862bdf6df2e1fbbcfe1ca2400c97af89962ac8b5402",
  bulkHelper: "f977611cff1215f59060c480c76683472440a0aabee0a560c86b7c3857a4ebc9",
};

function hash(value) {
  return require("node:crypto").createHash("sha256").update(value).digest("hex");
}

function functionBody(sql, signature) {
  const escaped = signature.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const expression = new RegExp(
    `CREATE (?:OR REPLACE )?FUNCTION ${escaped}\\([\\s\\S]*?AS (\\$[A-Za-z_0-9]*\\$)([\\s\\S]*?)\\1;`,
    "i",
  );
  const match = sql.match(expression);
  if (!match) throw new Error(`Could not extract reviewed function body: ${signature}`);
  return match[2];
}

function patchedBulkHelper(foundationSql) {
  let body = functionBody(
    foundationSql,
    "quote_studio_inventory_private.record_stock_movement",
  );
  const changes = [
    [
      "  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Login required'; END IF;",
      "\n  PERFORM quote_studio_inventory_private.require_bulk_product(p_product);",
    ],
    [
      "  WHERE product_id = p_product AND condition = 'legacy_unclassified'\n  FOR UPDATE;",
      "\n  IF v_balance.qty IS DISTINCT FROM v_stock.qty OR\n     (v_balance.qty > 0 AND v_balance.cost_status = ''verified'' AND v_balance.avg_cost IS DISTINCT FROM v_stock.avg_cost) THEN\n    RAISE EXCEPTION ''Legacy inventory requires reconciliation before stock movement'' USING ERRCODE = ''22023'';\n  END IF;",
    ],
  ];
  for (const [anchor, insertion] of changes) {
    if (body.split(anchor).length !== 2) throw new Error(`Bulk helper anchor mismatch: ${anchor}`);
    body = body.replace(anchor, `${anchor}${insertion}`);
  }
  return body;
}

function validateFingerprints(parts) {
  const bridge = parts[0].sql;
  const foundation = parts[1].sql;
  const hotfix = parts[2].sql;
  if (!bridge.includes(expected.bridgeStockInput) || !bridge.includes(expected.bridgeShiftInput)
      || !bridge.includes(expected.bridgeStockOutput) || !bridge.includes(expected.bridgeShiftOutput)) {
    throw new Error("LIVE bridge fingerprints differ from the inspected source or approved hotfix inputs");
  }
  if (hash(functionBody(bridge, "public.record_stock_movement")) !== expected.bridgeStockOutput
      || hash(functionBody(bridge, "public.submit_shift_report")) !== expected.bridgeShiftOutput) {
    throw new Error("LIVE bridge caller bodies do not match exact pre-hotfix fingerprints");
  }
  if (!hotfix.includes(expected.bridgeStockOutput) || !hotfix.includes(expected.bridgeShiftOutput)
      || !hotfix.includes(expected.hotfixStockOutput) || !hotfix.includes(expected.hotfixShiftOutput)) {
    throw new Error("Caller hotfix no longer accepts the canonical bridge hashes or expected outputs");
  }
  const sevenArgumentHelper = foundation.match(
    /CREATE OR REPLACE FUNCTION quote_studio_inventory_private\.record_stock_movement\(\s*p_product uuid, p_type text, p_quantity integer,\s*p_cost numeric DEFAULT NULL, p_reference text DEFAULT '', p_notes text DEFAULT '',\s*p_destination_id uuid DEFAULT NULL\s*\)[\s\S]*?AS \$function\$([\s\S]*?)\$function\$;/i,
  );
  if (!sevenArgumentHelper || hash(sevenArgumentHelper[1]) !== "91f1c14dd5b4307f48828608aa54826ad8747b5609c76583b0d01470aa3831bd") {
    throw new Error("Foundation seven-argument helper differs from the hotfix's exact accepted fingerprint");
  }
  if (hash(functionBody(parts[0].sql, "quote_studio_inventory_private.record_stock_movement"))
      !== expected.legacyHelper) {
    throw new Error("Bridge legacy helper differs from the reviewed secure-workflow helper");
  }
  if (hash(patchedBulkHelper(foundation)) !== expected.bulkHelper) {
    throw new Error("Bulk helper changes differ from the pinned post-migration fingerprint");
  }
}

function stripEnvelope(sql, label) {
  const normalized = sql.replace(/\r\n/g, "\n");
  const begin = normalized.match(/^\s*BEGIN;\s*$/gim) || [];
  const commit = normalized.match(/^\s*COMMIT;\s*$/gim) || [];
  if (begin.length !== 1 || commit.length !== 1) {
    throw new Error(`${label}: expected exactly one top-level BEGIN and COMMIT`);
  }
  let body = normalized.replace(/^\s*BEGIN;\s*$/gim, "").replace(/^\s*COMMIT;\s*$/gim, "");
  const localSettings = body.match(/^\s*SET LOCAL search_path\s*=\s*[^;]+;\s*$/gim) || [];
  if (localSettings.length > 1) throw new Error(`${label}: unexpected transaction settings`);
  body = body.replace(/^\s*SET LOCAL search_path\s*=\s*[^;]+;\s*$/gim, "");
  return body.trim();
}

const finalAssertions = `-- Final in-transaction assertions: canonical callers, helper resolution,
-- security properties, and direct/effective EXECUTE restrictions.
DO $inventory_2_atomic_postflight$
DECLARE
  stock oid := pg_catalog.to_regprocedure(
    'public.record_stock_movement(uuid,text,integer,numeric,text,text)'
  );
  shift_submit oid := pg_catalog.to_regprocedure('public.submit_shift_report(uuid)');
  active_helper oid := pg_catalog.to_regprocedure(
    'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text,uuid)'
  );
  legacy_helper oid := pg_catalog.to_regprocedure(
    'quote_studio_inventory_private.record_stock_movement_compat(uuid,text,integer,numeric,text,text)'
  );
BEGIN
  IF stock IS NULL OR shift_submit IS NULL OR active_helper IS NULL OR legacy_helper IS NULL
     OR pg_catalog.to_regprocedure(
       'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
     ) IS NOT NULL
     OR (SELECT count(*) FROM pg_catalog.pg_proc p
         JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'quote_studio_inventory_private'
           AND p.proname = 'record_stock_movement') <> 1 THEN
    RAISE EXCEPTION 'Final helper overload resolution is not unambiguous';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = stock AND p.proowner = 'postgres'::regrole
      AND p.prokind = 'f' AND p.prosecdef AND p.provolatile = 'v'
      AND p.proparallel = 'u' AND p.pronargdefaults = 3
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\\r\\n', E'\\n'), 'UTF8')), 'hex')
        = '${expected.hotfixStockOutput}'
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a
        WHERE a.grantee NOT IN (
          p.proowner, 'authenticated'::regrole, 'service_role'::regrole
        ) OR a.privilege_type <> 'EXECUTE' OR a.is_grantable
      )
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = shift_submit AND p.proowner = 'postgres'::regrole
      AND p.prokind = 'f' AND p.prosecdef AND p.provolatile = 'v'
      AND p.proparallel = 'u' AND p.pronargdefaults = 0
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\\r\\n', E'\\n'), 'UTF8')), 'hex')
        = '${expected.hotfixShiftOutput}'
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a
        WHERE a.grantee NOT IN (
          p.proowner, 'authenticated'::regrole, 'service_role'::regrole
        ) OR a.privilege_type <> 'EXECUTE' OR a.is_grantable
      )
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
  ) THEN
    RAISE EXCEPTION 'Final public caller fingerprints, security, or grants differ';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = active_helper AND p.proowner = 'postgres'::regrole
      AND p.prokind = 'f' AND NOT p.prosecdef
      AND p.provolatile = 'v' AND p.proparallel = 'u'
      AND p.pronargdefaults = 4
      AND p.proargnames = ARRAY[
        'p_product','p_type','p_quantity','p_cost','p_reference','p_notes','p_destination_id'
      ]::text[]
      AND p.proconfig = ARRAY['search_path=""']::text[]
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\\r\\n', E'\\n'), 'UTF8')), 'hex')
        = '${expected.bulkHelper}'
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a WHERE a.grantee <> p.proowner
      )
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = legacy_helper AND p.proowner = 'postgres'::regrole
      AND p.pronargdefaults = 3
      AND pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
        pg_catalog.replace(p.prosrc, E'\\r\\n', E'\\n'), 'UTF8')), 'hex')
        = '${expected.legacyHelper}'
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(
          coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
        ) a WHERE a.grantee <> p.proowner
      )
  ) THEN
    RAISE EXCEPTION 'Final private helper fingerprints, security, or grants differ';
  END IF;
END;
$inventory_2_atomic_postflight$;`;

function build() {
  const parts = sources.map(([relative, label]) => {
    const sql = fs.readFileSync(path.join(root, relative), "utf8").replace(/\r\n/g, "\n");
    return { relative, label, sql, body: stripEnvelope(sql, relative) };
  });
  validateFingerprints(parts);
  const sections = parts.map(({ relative, label, body }) =>
    `\n-- >>> BEGIN COMPONENT: ${label} (${relative}) >>>\n${body}\n-- <<< END COMPONENT: ${label} <<<\n`,
  );
  return `-- LIVE Inventory 2.0 atomic deployment package.
-- Target: LIVE fssyblwhkqfarpbjujsb; independently verify the dashboard project.
-- Requires explicit production approval, verified backup, and the prerequisite
-- checks in LIVE_DEPLOYMENT_PLAN.md. Not a migration-history replay script.
-- Run this entire file as one batch as postgres, with application inventory and
-- shift-report writes quiesced. Do not execute component files separately.
-- No inner BEGIN/COMMIT remains: any error aborts this one transaction and the
-- final COMMIT rolls back if the transaction is in failed state. Stop on the
-- first error and explicitly issue ROLLBACK before any retry.
-- Excludes the LIVE repair prerequisites. Apply reviewed
-- 08_repair_tracking_phase1.sql and 09_repair_tracking_product_selection.sql
-- separately before this atomic package; the STAGING repair migrations are
-- not deployable to LIVE.
BEGIN;
SET LOCAL search_path = pg_catalog, pg_temp;
SET LOCAL quote_studio.inventory2_atomic_deploy = 'on';
${sections.join("\n")}

${finalAssertions}

COMMIT;
`;
}

function main() {
  const content = build();
  if (process.argv.includes("--check")) {
    if (!fs.existsSync(outputPath) || fs.readFileSync(outputPath, "utf8") !== content) {
      console.error("Atomic deployment artifact is missing or stale. Regenerate it with this script.");
      process.exitCode = 1;
      return;
    }
    console.log("Atomic deployment artifact is current.");
    return;
  }
  fs.writeFileSync(outputPath, content, "utf8");
  console.log(`Wrote ${path.relative(root, outputPath)}.`);
}

module.exports = { build, expected, functionBody, patchedBulkHelper, stripEnvelope, validateFingerprints };

if (require.main === module) main();
