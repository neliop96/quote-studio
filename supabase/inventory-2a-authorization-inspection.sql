-- Quote Studio Inventory 2.0: read-only authorization inspection.
-- Target: bzejwackkozoqqrxfnrz (STAGING only).
-- Run in the STAGING SQL Editor as a privileged administrator.
-- This script returns one result set and never executes application functions.

WITH expected_functions(signature_text, function_oid) AS (
  VALUES
    (
      'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
      to_regprocedure('public.record_stock_movement(uuid,text,integer,numeric,text,text)')
    ),
    (
      'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)',
      to_regprocedure('quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)')
    ),
    (
      'public.submit_shift_report(uuid)',
      to_regprocedure('public.submit_shift_report(uuid)')
    ),
    (
      'quote_studio_account_private.is_account_approved()',
      to_regprocedure('quote_studio_account_private.is_account_approved()')
    ),
    (
      'quote_studio_account_private.require_account_approved()',
      to_regprocedure('quote_studio_account_private.require_account_approved()')
    )
),
function_metadata AS (
  SELECT
    e.signature_text,
    e.function_oid,
    pg_get_userbyid(p.proowner) AS owner_name,
    p.prosecdef AS security_definer,
    p.proconfig AS configuration,
    pg_get_functiondef(p.oid) AS definition
  FROM expected_functions AS e
  LEFT JOIN pg_catalog.pg_proc AS p ON p.oid = e.function_oid
),
roles AS (
  SELECT rolname
  FROM pg_catalog.pg_roles
  WHERE rolname IN ('anon', 'authenticated', 'service_role', 'postgres')
),
function_grants AS (
  SELECT
    f.signature_text,
    r.rolname,
    CASE
      WHEN f.function_oid IS NULL THEN NULL
      ELSE has_function_privilege(r.rolname, f.function_oid, 'EXECUTE')
    END AS can_execute
  FROM function_metadata AS f
  CROSS JOIN roles AS r
),
results(check_id, category, status, item, observed) AS (
  SELECT
    'definition.' || signature_text,
    'function definition',
    CASE WHEN function_oid IS NULL THEN 'FAIL' ELSE 'PASS' END,
    signature_text,
    CASE
      WHEN function_oid IS NULL THEN 'missing'
      ELSE 'owner=' || owner_name
        || '; security_definer=' || security_definer::text
        || '; config=' || coalesce(array_to_string(configuration, ', '), 'none')
        || E'\n' || definition
    END
  FROM function_metadata

  UNION ALL

  SELECT
    'authorization.' || signature_text,
    'authorization compatibility',
    CASE
      WHEN function_oid IS NULL THEN 'FAIL'
      WHEN signature_text = 'public.record_stock_movement(uuid,text,integer,numeric,text,text)'
       AND security_definer THEN 'PASS'
      WHEN signature_text = 'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
       AND NOT security_definer THEN 'PASS'
      WHEN signature_text = 'public.submit_shift_report(uuid)'
       AND security_definer THEN 'UNKNOWN'
      WHEN signature_text = 'quote_studio_account_private.is_account_approved()'
       AND security_definer THEN 'PASS'
      WHEN signature_text = 'quote_studio_account_private.require_account_approved()'
       AND security_definer THEN 'PASS'
      ELSE 'FAIL'
    END,
    signature_text,
    'Repository expectation must be checked against the returned definition;'
      || ' approval checks are not inferred from SECURITY DEFINER alone'
  FROM function_metadata

  UNION ALL

  SELECT
    'grant.' || signature_text || '.' || rolname,
    'function EXECUTE grant',
    CASE
      WHEN can_execute IS NULL THEN 'FAIL'
      WHEN signature_text IN (
        'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
        'public.submit_shift_report(uuid)'
      ) AND rolname = 'authenticated' AND can_execute THEN 'PASS'
      WHEN signature_text IN (
        'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
        'public.submit_shift_report(uuid)'
      ) AND rolname = 'anon' AND NOT can_execute THEN 'PASS'
      WHEN signature_text IN (
        'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
        'public.submit_shift_report(uuid)'
      ) AND rolname = 'service_role' AND can_execute THEN 'PASS'
      WHEN signature_text IN (
        'public.record_stock_movement(uuid,text,integer,numeric,text,text)',
        'public.submit_shift_report(uuid)'
      ) AND rolname = 'postgres' AND can_execute THEN 'PASS'
      WHEN signature_text = 'quote_studio_account_private.is_account_approved()'
       AND rolname = 'authenticated' AND can_execute THEN 'PASS'
      WHEN signature_text = 'quote_studio_account_private.is_account_approved()'
       AND rolname IN ('anon', 'service_role') AND NOT can_execute THEN 'PASS'
      WHEN signature_text = 'quote_studio_account_private.require_account_approved()'
       AND rolname IN ('anon', 'authenticated', 'service_role')
       AND NOT can_execute THEN 'PASS'
      WHEN signature_text IN (
        'quote_studio_account_private.is_account_approved()',
        'quote_studio_account_private.require_account_approved()',
        'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
      ) AND rolname = 'postgres' AND can_execute THEN 'PASS'
      WHEN signature_text = 'quote_studio_inventory_private.record_stock_movement(uuid,text,integer,numeric,text,text)'
       AND NOT can_execute THEN 'PASS'
      ELSE 'FAIL'
    END,
    signature_text || ' as ' || rolname,
    'execute=' || coalesce(can_execute::text, 'unknown')
  FROM function_grants

  UNION ALL

  SELECT
    'body.record_stock_movement.approval',
    'legacy RPC static guard',
    CASE
      WHEN definition ILIKE '%require_account_approved%' THEN 'PASS'
      WHEN definition IS NULL THEN 'UNKNOWN'
      ELSE 'FAIL'
    END,
    'public.record_stock_movement',
    'Static evidence only: require_account_approved() is present; runtime rejection remains UNKNOWN'
  FROM function_metadata
  WHERE signature_text = 'public.record_stock_movement(uuid,text,integer,numeric,text,text)'

  UNION ALL

  SELECT
    'body.submit_shift_report.compatibility',
    'shift-report helper compatibility',
    CASE
      WHEN definition ILIKE '%quote_studio_inventory_private.record_stock_movement%'
       AND definition ILIKE '%created_by%'
       AND definition ILIKE '%status%' THEN 'PASS'
      WHEN definition IS NULL THEN 'UNKNOWN'
      ELSE 'FAIL'
    END,
    'public.submit_shift_report',
    'Expected to call the six-argument private helper and enforce ownership/status'
  FROM function_metadata
  WHERE signature_text = 'public.submit_shift_report(uuid)'

  UNION ALL

  SELECT
    'body.submit_shift_report.approval',
    'shift-report static guard',
    CASE
      WHEN definition ILIKE '%require_account_approved%' THEN 'PASS'
      WHEN definition IS NULL THEN 'UNKNOWN'
      ELSE 'FAIL'
    END,
    'public.submit_shift_report',
    'Static evidence only: require_account_approved() is present; runtime rejection remains UNKNOWN'
  FROM function_metadata
  WHERE signature_text = 'public.submit_shift_report(uuid)'

  UNION ALL

  SELECT
    'body.require_account_approved.logic',
    'approval wrapper static logic',
    CASE
      WHEN definition ILIKE '%is_account_approved%'
       AND definition ILIKE '%IF NOT%'
       AND definition ILIKE '%RAISE EXCEPTION%' THEN 'PASS'
      WHEN definition IS NULL THEN 'UNKNOWN'
      ELSE 'FAIL'
    END,
    'quote_studio_account_private.require_account_approved()',
    'Static evidence only: wrapper delegates to is_account_approved() and raises on false'
  FROM function_metadata
  WHERE signature_text = 'quote_studio_account_private.require_account_approved()'

  UNION ALL

  SELECT
    'body.is_account_approved.revocation_logic',
    'approval predicate static logic',
    CASE
      WHEN definition ILIKE '%revoked_at%'
       AND definition ILIKE '%IS NULL%'
       AND definition ILIKE '%auth.uid()%' THEN 'PASS'
      WHEN definition IS NULL THEN 'UNKNOWN'
      ELSE 'FAIL'
    END,
    'quote_studio_account_private.is_account_approved()',
    'Static evidence only: active approval requires the current auth.uid() and revoked_at IS NULL'
  FROM function_metadata
  WHERE signature_text = 'quote_studio_account_private.is_account_approved()'

  UNION ALL

  SELECT
    'runtime.approval.rejection',
    'runtime authorization',
    'UNKNOWN',
    'unapproved and revoked accounts',
    'Not executed by this read-only inspection; controlled role testing is required'
)
SELECT check_id, category, status, item, observed
FROM results
ORDER BY CASE status WHEN 'FAIL' THEN 1 WHEN 'UNKNOWN' THEN 2 ELSE 3 END, check_id;
