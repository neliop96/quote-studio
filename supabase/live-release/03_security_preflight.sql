-- Quote Studio LIVE security-release preflight (read-only, single SELECT).
-- Run as postgres in a direct session on LIVE only, after live-release/01 and 02
-- are installed and before 20261025230000/233000/234000 and the approval migration.
-- It reports PASS/FAIL/INFO rows; no email or Auth UUID is returned.
-- It modifies nothing. Any FAIL, SQL error, or OVERALL FAIL is a stop condition.
-- The owner UUID below is the verified LIVE owner. Never use the STAGING UUID.

SELECT check_name, result, detail
FROM (
WITH
parameters AS (
  SELECT 'd2ae9c42-23bf-4e53-a9dd-343088c5afa3'::uuid AS live_owner_id
),
expected_tables(table_name) AS (
  VALUES
    ('customers'), ('employee_shift_default_history'), ('estimate_number_settings'),
    ('inventory'), ('products'), ('profiles'), ('projects'), ('quotation_email_log'),
    ('quote_settings'), ('quote_status_history'), ('quotes'), ('shift_alert_reads'),
    ('shift_alert_settings'), ('shift_alerts'), ('shift_assignment_override_history'),
    ('shift_reports'), ('shift_schedule_instances'), ('shift_schedule_settings'),
    ('shift_schedule_templates'), ('shift_schedule_time_zone_history'), ('stock_movements')
),
-- State after live-release/01 and 02: the 24 original functions, 4 callable
-- estimate functions and 3 estimate trigger functions. manage_profile and
-- profile_role_write_guard must still be absent.
expected_functions(identity) AS (
  VALUES
    ('public.admin_delete_quote(uuid)'),
    ('public.create_custom_shift(text, timestamp without time zone, timestamp without time zone)'),
    ('public.create_estimate_revision(uuid)'),
    ('public.create_shift_alerts_for_submitted_report()'),
    ('public.generate_estimate_number()'),
    ('public.get_estimate_number_settings()'),
    ('public.get_my_shift_alerts()'),
    ('public.get_scheduled_shift_at(timestamp with time zone)'),
    ('public.get_shift_alert_settings()'),
    ('public.get_shift_schedule(date, date, boolean)'),
    ('public.get_shift_schedule_admin_data()'),
    ('public.get_shift_schedule_settings()'),
    ('public.inventory_movement_actor_names()'),
    ('public.is_admin()'),
    ('public.mark_shift_alert_read(uuid)'),
    ('public.materialize_shift_schedule(date, date)'),
    ('public.quote_estimate_guard()'),
    ('public.quote_estimate_truncate_guard()'),
    ('public.quote_status_history_recorder()'),
    ('public.quote_studio_business_date()'),
    ('public.record_stock_movement(uuid, text, integer, numeric, text, text)'),
    ('public.save_estimate_number_settings(text, integer)'),
    ('public.save_shift_alert_settings(text[])'),
    ('public.set_employee_default_shift(uuid, text)'),
    ('public.set_estimate_decision(uuid, text)'),
    ('public.set_reorder_level(uuid, integer)'),
    ('public.set_shift_instance_assignment(uuid, uuid, boolean)'),
    ('public.set_shift_schedule_time_zone(text)'),
    ('public.set_stock_movement_archived(uuid, boolean)'),
    ('public.submit_shift_report(uuid)'),
    ('public.sync_estimate_statuses()')
),
public_tables AS (
  SELECT relation.relname AS table_name, relation.relrowsecurity AS rls_enabled
  FROM pg_catalog.pg_class AS relation
  JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = relation.relnamespace
  WHERE namespace.nspname = 'public' AND relation.relkind IN ('r', 'p')
),
public_functions AS (
  SELECT
    routine.oid,
    routine.proname,
    format('%I.%I(%s)', namespace.nspname, routine.proname, coalesce((
      SELECT string_agg(pg_catalog.format_type(argument.type_oid, NULL), ', '
                        ORDER BY argument.ordinality)
      FROM unnest(routine.proargtypes::oid[])
        WITH ORDINALITY AS argument(type_oid, ordinality)
    ), '')) AS identity
  FROM pg_catalog.pg_proc AS routine
  JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = routine.pronamespace
  WHERE namespace.nspname = 'public' AND routine.prokind = 'f'
),
function_diff AS (
  SELECT
    (SELECT array_agg(e.identity ORDER BY e.identity COLLATE "C")
     FROM expected_functions AS e
     WHERE NOT EXISTS (SELECT 1 FROM public_functions AS f WHERE f.identity = e.identity)) AS missing,
    (SELECT array_agg(f.identity ORDER BY f.identity COLLATE "C")
     FROM public_functions AS f
     WHERE NOT EXISTS (SELECT 1 FROM expected_functions AS e WHERE e.identity = f.identity)) AS unexpected
),
table_diff AS (
  SELECT
    (SELECT array_agg(e.table_name ORDER BY e.table_name)
     FROM expected_tables AS e
     WHERE NOT EXISTS (SELECT 1 FROM public_tables AS t WHERE t.table_name = e.table_name)) AS missing,
    (SELECT array_agg(t.table_name ORDER BY t.table_name)
     FROM public_tables AS t
     WHERE NOT EXISTS (SELECT 1 FROM expected_tables AS e WHERE e.table_name = t.table_name)) AS unexpected
),
owner_state AS (
  SELECT
    EXISTS (
      SELECT 1 FROM public.profiles AS p, parameters AS x WHERE p.id = x.live_owner_id
    ) AS profile_exists,
    EXISTS (
      SELECT 1 FROM public.profiles AS p, parameters AS x
      WHERE p.id = x.live_owner_id AND p.role = 'owner'
    ) AS role_is_owner,
    EXISTS (
      SELECT 1 FROM auth.users AS u, parameters AS x
      WHERE u.id = x.live_owner_id AND u.email_confirmed_at IS NOT NULL
    ) AS email_confirmed,
    EXISTS (
      SELECT 1 FROM auth.users AS u, parameters AS x
      WHERE u.id = x.live_owner_id
        AND (u.banned_until IS NULL OR u.banned_until <= now())
    ) AS not_banned,
    (SELECT count(*) FROM public.profiles WHERE role = 'owner') AS owner_profiles
),
checks AS (
  SELECT 'current_user is postgres' AS check_name,
    CASE WHEN current_user = 'postgres' THEN 'PASS' ELSE 'FAIL' END AS result,
    format('current_user is %I', current_user) AS detail
  UNION ALL SELECT 'session_user is postgres (required for owner bootstrap)',
    CASE WHEN session_user = 'postgres' THEN 'PASS' ELSE 'FAIL' END,
    format('session_user is %I', session_user)
  UNION ALL SELECT 'PostgreSQL 17 or newer',
    CASE WHEN current_setting('server_version_num')::integer >= 170000 THEN 'PASS' ELSE 'FAIL' END,
    format('server_version_num %s', current_setting('server_version_num'))
  UNION ALL SELECT 'Supabase roles exist',
    CASE WHEN pg_catalog.to_regrole('anon') IS NOT NULL
      AND pg_catalog.to_regrole('authenticated') IS NOT NULL
      AND pg_catalog.to_regrole('service_role') IS NOT NULL
      AND pg_catalog.to_regrole('postgres') IS NOT NULL THEN 'PASS' ELSE 'FAIL' END,
    'anon, authenticated, service_role, postgres'
  UNION ALL SELECT 'Auth helpers auth.uid() and auth.jwt() exist',
    CASE WHEN pg_catalog.to_regprocedure('auth.uid()') IS NOT NULL
      AND pg_catalog.to_regprocedure('auth.jwt()') IS NOT NULL THEN 'PASS' ELSE 'FAIL' END,
    'Required by the profile guard and manage_profile'
  UNION ALL SELECT 'Exactly the 21 reviewed public tables',
    CASE WHEN (SELECT count(*) FROM public_tables) = 21
      AND table_diff.missing IS NULL AND table_diff.unexpected IS NULL THEN 'PASS' ELSE 'FAIL' END,
    format('count %s; missing %s; unexpected %s',
      (SELECT count(*) FROM public_tables), table_diff.missing, table_diff.unexpected)
  FROM table_diff
  UNION ALL SELECT 'Every public table has RLS enabled',
    CASE WHEN NOT EXISTS (SELECT 1 FROM public_tables WHERE NOT rls_enabled) THEN 'PASS' ELSE 'FAIL' END,
    coalesce((SELECT string_agg(table_name, ', ' ORDER BY table_name)
              FROM public_tables WHERE NOT rls_enabled), 'none without RLS')
  UNION ALL SELECT 'Migration 01/02 installed (history, quote_version_at, three triggers)',
    CASE WHEN pg_catalog.to_regclass('public.quote_status_history') IS NOT NULL
      AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute
                  WHERE attrelid = pg_catalog.to_regclass('public.quotation_email_log')
                    AND attname = 'quote_version_at' AND attnum > 0 AND NOT attisdropped)
      AND (SELECT count(*) FROM pg_catalog.pg_trigger
           WHERE tgrelid = pg_catalog.to_regclass('public.quotes') AND NOT tgisinternal
             AND tgname IN ('quotes_estimate_guard', 'quotes_estimate_truncate_guard',
                            'quotes_status_history_recorder')) = 3
      AND EXISTS (SELECT 1 FROM pg_catalog.pg_proc AS p
                  WHERE p.oid = pg_catalog.to_regprocedure('public.sync_estimate_statuses()')
                    AND p.prosrc LIKE '%quote_version_at%') THEN 'PASS' ELSE 'FAIL' END,
    'Version-binding sync function and estimate triggers'
  UNION ALL SELECT 'Public function set equals the reviewed 31 (no profile-hardening functions yet)',
    CASE WHEN function_diff.missing IS NULL AND function_diff.unexpected IS NULL THEN 'PASS' ELSE 'FAIL' END,
    format('missing %s; unexpected %s', function_diff.missing, function_diff.unexpected)
  FROM function_diff
  UNION ALL SELECT 'Account-approval and profile-hardening objects absent',
    CASE WHEN pg_catalog.to_regnamespace('quote_studio_account_private') IS NULL
      AND pg_catalog.to_regprocedure('public.manage_profile(uuid,text,text)') IS NULL
      AND pg_catalog.to_regprocedure('public.profile_role_write_guard()') IS NULL
      AND pg_catalog.to_regprocedure('public.is_account_approved()') IS NULL THEN 'PASS' ELSE 'FAIL' END,
    'A present object means a prior partial run; reconcile instead of replaying'
  UNION ALL SELECT 'profiles is postgres-owned, RLS enabled, not FORCE RLS',
    CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_class
      WHERE oid = 'public.profiles'::pg_catalog.regclass AND relrowsecurity
        AND NOT relforcerowsecurity
        AND relowner = 'postgres'::pg_catalog.regrole::oid) THEN 'PASS' ELSE 'FAIL' END,
    'Required by 20261025234000'
  UNION ALL SELECT 'All profile roles are supported by the role check',
    CASE WHEN NOT EXISTS (SELECT 1 FROM public.profiles
      WHERE role IS NULL OR role NOT IN
        ('owner', 'admin', 'manager', 'supervisor', 'user', 'viewer', 'employee')) THEN 'PASS' ELSE 'FAIL' END,
    format('%s profiles have an unsupported role',
      (SELECT count(*) FROM public.profiles WHERE role IS NULL OR role NOT IN
        ('owner', 'admin', 'manager', 'supervisor', 'user', 'viewer', 'employee')))
  UNION ALL SELECT 'No unreviewed custom triggers on profiles',
    CASE WHEN NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger
      WHERE tgrelid = 'public.profiles'::pg_catalog.regclass AND NOT tgisinternal) THEN 'PASS' ELSE 'FAIL' END,
    format('%s custom triggers', (SELECT count(*) FROM pg_catalog.pg_trigger
      WHERE tgrelid = 'public.profiles'::pg_catalog.regclass AND NOT tgisinternal))
  UNION ALL SELECT 'Profile SELECT policy uses auth.uid() and is_admin()',
    CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_policy
      WHERE polrelid = 'public.profiles'::pg_catalog.regclass
        AND polname = 'profile read own or admin' AND polcmd = 'r'
        AND polroles @> ARRAY['authenticated'::pg_catalog.regrole::oid]
        AND pg_catalog.pg_get_expr(polqual, polrelid) ILIKE '%auth.uid%'
        AND pg_catalog.pg_get_expr(polqual, polrelid) ILIKE '%is_admin%') THEN 'PASS' ELSE 'FAIL' END,
    '20261025234000 asserts this policy and aborts without it'
  UNION ALL SELECT 'quote_settings has no unreviewed permissive write policy',
    CASE WHEN NOT EXISTS (SELECT 1 FROM pg_catalog.pg_policy
      WHERE polrelid = 'public.quote_settings'::pg_catalog.regclass AND polpermissive
        AND polcmd IN ('a', 'w', '*')
        AND polname NOT IN ('Admins insert quotation defaults', 'Admins update quotation defaults')) THEN 'PASS' ELSE 'FAIL' END,
    'Stricter than the migration: also rejects FOR ALL permissive policies'
  UNION ALL SELECT 'LIVE owner profile exists with role owner',
    CASE WHEN owner_state.profile_exists AND owner_state.role_is_owner THEN 'PASS' ELSE 'FAIL' END,
    format('profile exists %s; role owner %s', owner_state.profile_exists, owner_state.role_is_owner)
  FROM owner_state
  UNION ALL SELECT 'LIVE owner Auth email confirmed and account not banned',
    CASE WHEN owner_state.email_confirmed AND owner_state.not_banned THEN 'PASS' ELSE 'FAIL' END,
    format('email confirmed %s; not banned %s', owner_state.email_confirmed, owner_state.not_banned)
  FROM owner_state
  UNION ALL SELECT 'At least one owner profile and no unexpected owner count',
    CASE WHEN owner_state.owner_profiles >= 1 THEN 'PASS' ELSE 'FAIL' END,
    format('%s owner profiles (bootstrap approves only the verified UUID)', owner_state.owner_profiles)
  FROM owner_state
  UNION ALL SELECT 'INFO current is_admin() recognizes owner',
    'INFO',
    CASE WHEN (SELECT p.prosrc FROM pg_catalog.pg_proc AS p
               WHERE p.oid = pg_catalog.to_regprocedure('public.is_admin()')) LIKE '%owner%'
      THEN 'already owner-aware' ELSE '20261025234000 extends is_admin() from admin-only to owner/admin' END
  UNION ALL SELECT 'INFO profile roles (record before change)',
    'INFO',
    coalesce((SELECT string_agg(role || '=' || n, ', ' ORDER BY role)
      FROM (SELECT role, count(*) AS n FROM public.profiles GROUP BY role) AS r), 'no profiles')
  UNION ALL SELECT 'INFO accounts pending after approval gate (all but bootstrapped owner)',
    'INFO',
    format('%s profiles will need owner approval; Auth users %s; profiles %s',
      (SELECT count(*) FROM public.profiles
         WHERE id <> (SELECT live_owner_id FROM parameters)),
      (SELECT count(*) FROM auth.users), (SELECT count(*) FROM public.profiles))
  UNION ALL SELECT 'INFO profiles fingerprint (record; must match post-deploy)',
    'INFO',
    coalesce((SELECT md5(string_agg(
      id::text || ':' || coalesce(full_name, '') || ':' || role, '|' ORDER BY id::text))
      FROM public.profiles), 'empty')
  UNION ALL SELECT 'INFO business row counts (record; must match post-deploy)',
    'INFO',
    format('quotes %s; customers %s; products %s; stock_movements %s; shift_reports %s',
      (SELECT count(*) FROM public.quotes), (SELECT count(*) FROM public.customers),
      (SELECT count(*) FROM public.products), (SELECT count(*) FROM public.stock_movements),
      (SELECT count(*) FROM public.shift_reports))
  UNION ALL SELECT 'INFO bodies 20261025234000 will replace (record md5 for review)',
    'INFO',
    coalesce((SELECT string_agg(p.proname || '=' || md5(p.prosrc), ', ' ORDER BY p.proname)
      FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname IN (
        'is_admin', 'admin_delete_quote', 'set_stock_movement_archived',
        'save_estimate_number_settings', 'get_shift_alert_settings',
        'save_shift_alert_settings', 'create_shift_alerts_for_submitted_report')), 'none')
  UNION ALL SELECT 'INFO auth.users custom triggers (profile provisioning/deletion path)',
    'INFO',
    format('%s custom triggers; 20261026140000 lifecycle is not part of this release',
      (SELECT count(*) FROM pg_catalog.pg_trigger
       WHERE tgrelid = 'auth.users'::pg_catalog.regclass AND NOT tgisinternal))
  UNION ALL SELECT 'INFO inventory private schema (secure inventory migration 20261025150000)',
    'INFO',
    CASE WHEN pg_catalog.to_regnamespace('quote_studio_inventory_private') IS NOT NULL
      THEN 'present' ELSE 'absent: secure inventory workflow is not installed on LIVE' END
)
SELECT check_name, result, detail FROM checks
UNION ALL
SELECT 'OVERALL',
  CASE WHEN count(*) FILTER (WHERE result = 'FAIL') = 0 THEN 'PASS' ELSE 'FAIL' END,
  format('%s failing checks', count(*) FILTER (WHERE result = 'FAIL'))
FROM checks
) AS report
ORDER BY CASE result WHEN 'FAIL' THEN 0 WHEN 'PASS' THEN 1 ELSE 2 END, check_name;
