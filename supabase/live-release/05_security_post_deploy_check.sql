-- Quote Studio LIVE security post-deploy check (read-only). Run as postgres.
-- expected_fingerprint is the profiles fingerprint recorded by the LIVE 03 preflight.
-- Any FAIL means keep traffic closed.
-- Run this after BOTH 20261102010000 (security) and 20261104010000 (audit history) are applied:
-- the two audit-history checks FAIL until the audit migration is installed. The 30-RPC guard
-- check is unchanged; the audit RPC is verified by its exact identity in a dedicated check.

SELECT check_name, result, detail
FROM (
WITH
parameters AS (
  SELECT 'd2ae9c42-23bf-4e53-a9dd-343088c5afa3'::uuid AS live_owner_id,
         'e46a4715f9ebddf1c667c7f33e800d0c'::text AS expected_fingerprint
),
tables(table_name) AS (
  VALUES ('customers'), ('employee_shift_default_history'), ('estimate_number_settings'),
    ('inventory'), ('products'), ('projects'), ('quotation_email_log'), ('quote_settings'),
    ('quote_status_history'), ('quotes'), ('shift_alert_reads'), ('shift_alert_settings'),
    ('shift_alerts'), ('shift_assignment_override_history'), ('shift_reports'),
    ('shift_schedule_instances'), ('shift_schedule_settings'), ('shift_schedule_templates'),
    ('shift_schedule_time_zone_history'), ('stock_movements')
),
guarded AS (
  SELECT r.oid, r.prosrc
  FROM pg_catalog.pg_proc AS r
  JOIN pg_catalog.pg_namespace AS n ON n.oid = r.pronamespace
  WHERE n.nspname = 'public' AND r.prokind = 'f' AND r.prosecdef
    AND r.prorettype <> 'trigger'::pg_catalog.regtype
    AND r.oid <> pg_catalog.to_regprocedure('public.is_admin()')
    AND r.oid <> pg_catalog.to_regprocedure('public.is_account_approved()')
    AND r.oid IS DISTINCT FROM pg_catalog.to_regprocedure('public.list_account_approval_audit(integer,bigint)')
    AND pg_catalog.has_function_privilege('authenticated', r.oid, 'EXECUTE')
),
checks AS (
  SELECT 'Owner approved with bootstrap audit' AS check_name,
    CASE WHEN EXISTS (
      SELECT 1 FROM quote_studio_account_private.account_approvals a, parameters x
      JOIN public.profiles p ON p.id = x.live_owner_id AND p.role = 'owner'
      WHERE a.user_id = x.live_owner_id AND a.revoked_at IS NULL)
     AND EXISTS (
      SELECT 1 FROM quote_studio_account_private.account_approval_audit u
      WHERE u.event_type = 'bootstrap') THEN 'PASS' ELSE 'FAIL' END AS result,
    'Verified LIVE owner only' AS detail
  UNION ALL SELECT 'Exactly one approved owner (no extra approvals yet unless intended)',
    'INFO',
    format('%s active approvals',
      (SELECT count(*) FROM quote_studio_account_private.account_approvals WHERE revoked_at IS NULL))
  UNION ALL SELECT 'Profiles unchanged (role/name fingerprint)',
    CASE WHEN (SELECT md5(string_agg(id::text || ':' || coalesce(full_name, '') || ':' || role,
      '|' ORDER BY id::text)) FROM public.profiles) = (SELECT expected_fingerprint FROM parameters)
      THEN 'PASS' ELSE 'FAIL' END,
    'Compared with the value recorded by 03'
  UNION ALL SELECT 'Business row counts unchanged from preflight',
    CASE WHEN (SELECT count(*) FROM public.quotes) = 1
      AND (SELECT count(*) FROM public.customers) = 5
      AND (SELECT count(*) FROM public.products) = 77
      AND (SELECT count(*) FROM public.stock_movements) = 3
      AND (SELECT count(*) FROM public.shift_reports) = 2 THEN 'PASS' ELSE 'FAIL' END,
    'Expected quotes=1, customers=5, products=77, stock_movements=3, shift_reports=2'
  UNION ALL SELECT 'All 20 business tables: RLS and restrictive approval policy',
    CASE WHEN (SELECT count(*) FROM tables t
      JOIN pg_catalog.pg_class c ON c.oid = pg_catalog.to_regclass('public.' || t.table_name)
      WHERE c.relrowsecurity AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_policy p
        WHERE p.polrelid = c.oid AND p.polname = 'quote_studio_approved_account_gate'
          AND NOT p.polpermissive AND p.polcmd = '*'
          AND pg_catalog.to_regrole('authenticated')::oid = ANY (p.polroles)
          AND pg_catalog.pg_get_expr(p.polqual, p.polrelid) LIKE '%is_account_approved%'
          AND pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid) LIKE '%is_account_approved%')) = 20
      THEN 'PASS' ELSE 'FAIL' END,
    '20 expected'
  UNION ALL SELECT 'Exactly 30 authenticated SECURITY DEFINER RPCs carry the approval guard',
    CASE WHEN count(*) = 30 AND bool_and(prosrc LIKE
      '%quote_studio_account_private.require_account_approved()%') THEN 'PASS' ELSE 'FAIL' END,
    format('%s found', count(*))
  FROM guarded
  UNION ALL SELECT 'Owner-only audit RPC has exact identity, guards and privileges',
    CASE WHEN
      (SELECT count(*) FROM pg_catalog.pg_proc f
        JOIN pg_catalog.pg_namespace s ON s.oid = f.pronamespace
        WHERE s.nspname = 'public' AND f.proname = 'list_account_approval_audit') = 1
      AND EXISTS (SELECT 1 FROM pg_catalog.pg_proc f
        WHERE f.oid = pg_catalog.to_regprocedure('public.list_account_approval_audit(integer,bigint)')
          AND f.prokind = 'f' AND f.prosecdef
          AND f.proowner = pg_catalog.to_regrole('postgres')
          AND f.proconfig @> ARRAY['search_path=""']
          AND f.prosrc LIKE '%quote_studio_account_private.require_account_approved()%'
          AND f.prosrc LIKE '%caller.role = ''owner''%'
          AND f.prosrc LIKE '%least(p_limit, 200)%')
      AND pg_catalog.has_function_privilege('authenticated', 'public.list_account_approval_audit(integer,bigint)', 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('anon', 'public.list_account_approval_audit(integer,bigint)', 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('service_role', 'public.list_account_approval_audit(integer,bigint)', 'EXECUTE')
      AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_proc f,
          LATERAL aclexplode(coalesce(f.proacl, acldefault('f', f.proowner))) a
        WHERE f.oid = pg_catalog.to_regprocedure('public.list_account_approval_audit(integer,bigint)')
          AND a.grantee = 0)
      THEN 'PASS' ELSE 'FAIL' END,
    'authenticated only; owner role enforced in SQL'
  UNION ALL SELECT 'Audit table append-only (ENABLE ALWAYS triggers)',
    CASE WHEN (SELECT count(*) FROM pg_catalog.pg_trigger t
      WHERE t.tgrelid = pg_catalog.to_regclass('quote_studio_account_private.account_approval_audit')
        AND NOT t.tgisinternal AND t.tgenabled = 'A'
        AND t.tgname IN ('account_approval_audit_no_row_change', 'account_approval_audit_no_truncate')) = 2
      THEN 'PASS' ELSE 'FAIL' END,
    'Privileged owners can still bypass the triggers'
  UNION ALL SELECT 'is_admin() requires approval and owner/admin role',
    CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_proc r
      WHERE r.oid = pg_catalog.to_regprocedure('public.is_admin()') AND r.prosecdef
        AND r.prosrc LIKE '%is_account_approved%' AND r.prosrc LIKE '%owner%'
        AND r.prosrc LIKE '%admin%') THEN 'PASS' ELSE 'FAIL' END,
    'Owner is admin-equivalent only while approved'
  UNION ALL SELECT 'Profile hardening installed (guard trigger, manage_profile, role check)',
    CASE WHEN pg_catalog.to_regprocedure('public.manage_profile(uuid,text,text)') IS NOT NULL
      AND pg_catalog.to_regprocedure('public.profile_role_write_guard()') IS NOT NULL
      AND (SELECT count(*) FROM pg_catalog.pg_trigger
           WHERE tgrelid = 'public.profiles'::pg_catalog.regclass AND NOT tgisinternal
             AND tgname IN (SELECT t.tgname FROM pg_catalog.pg_trigger t
               WHERE t.tgfoid = pg_catalog.to_regprocedure('public.profile_role_write_guard()')::oid)) = 1
      AND EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.profiles'::pg_catalog.regclass AND conname = 'profiles_role_check')
      THEN 'PASS' ELSE 'FAIL' END,
    'From 20261025234000'
  UNION ALL SELECT 'Authenticated cannot write profiles.role or INSERT/DELETE profiles',
    CASE WHEN NOT pg_catalog.has_column_privilege('authenticated', 'public.profiles', 'role', 'UPDATE')
      AND NOT pg_catalog.has_table_privilege('authenticated', 'public.profiles', 'INSERT')
      AND NOT pg_catalog.has_table_privilege('authenticated', 'public.profiles', 'DELETE')
      THEN 'PASS' ELSE 'FAIL' END,
    'Role changes go through manage_profile only'
  UNION ALL SELECT 'No anon or TRUNCATE privileges on public tables',
    CASE WHEN NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
        AND (pg_catalog.has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE')
          OR pg_catalog.has_table_privilege('authenticated', c.oid, 'TRUNCATE')
          OR pg_catalog.has_table_privilege('service_role', c.oid, 'TRUNCATE')))
      THEN 'PASS' ELSE 'FAIL' END,
    'Checked for anon, authenticated and service_role'
  UNION ALL SELECT 'Approval registry/audit not directly granted to app roles',
    CASE WHEN NOT EXISTS (
      SELECT 1 FROM (VALUES ('anon'), ('authenticated'), ('service_role')) r(role_name)
      CROSS JOIN (VALUES ('quote_studio_account_private.account_approvals'),
                         ('quote_studio_account_private.account_approval_audit')) t(rel)
      WHERE pg_catalog.has_table_privilege(r.role_name, t.rel,
        'SELECT, INSERT, UPDATE, DELETE, TRUNCATE')) THEN 'PASS' ELSE 'FAIL' END,
    'Registry is reachable only through the approval functions'
)
SELECT check_name, result, detail FROM checks
UNION ALL
SELECT 'OVERALL',
  CASE WHEN count(*) FILTER (WHERE result = 'FAIL') = 0 THEN 'PASS' ELSE 'FAIL' END,
  format('%s failing checks', count(*) FILTER (WHERE result = 'FAIL'))
FROM checks
) AS report
ORDER BY CASE result WHEN 'FAIL' THEN 0 WHEN 'PASS' THEN 1 ELSE 2 END, check_name;

-- Run separately as postgres: the access checks under the owner's claims.
-- BEGIN;
-- SET LOCAL ROLE authenticated;
-- SELECT set_config('request.jwt.claims',
--   '{"sub":"d2ae9c42-23bf-4e53-a9dd-343088c5afa3","role":"authenticated"}', true);
-- SELECT public.is_account_approved() AS approved, public.is_admin() AS admin;
-- ROLLBACK;
