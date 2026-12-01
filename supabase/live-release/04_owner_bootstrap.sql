-- Quote Studio LIVE owner bootstrap. Run ONCE, immediately after
-- 20261102010000_account_approval_hardening.sql, in a direct postgres session.
-- Edit only bootstrap_reference below. Any guard failure aborts with no change.

DO $live_owner_bootstrap$
DECLARE
  live_owner_id constant uuid := 'd2ae9c42-23bf-4e53-a9dd-343088c5afa3';
  staging_owner_id constant uuid := '7b49f0ba-40e4-4ff1-8dec-eee9f8b012c7';
  bootstrap_reference constant text := 'LIVE security release 2026-11-04: preflight OVERALL PASS; owner role and confirmed email independently verified';
BEGIN
  IF live_owner_id = staging_owner_id THEN
    RAISE EXCEPTION 'Refusing to bootstrap the STAGING owner UUID on LIVE';
  END IF;
  IF bootstrap_reference LIKE '%REPLACE_WITH%'
     OR char_length(bootstrap_reference) NOT BETWEEN 12 AND 500 THEN
    RAISE EXCEPTION 'Set bootstrap_reference to the real LIVE change ticket first';
  END IF;
  IF session_user <> 'postgres' OR current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run from a direct postgres session';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = live_owner_id AND role = 'owner'
  ) THEN
    RAISE EXCEPTION 'LIVE owner profile with role owner not found';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM auth.users
    WHERE id = live_owner_id AND email_confirmed_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'LIVE owner Auth email is not confirmed';
  END IF;

  PERFORM quote_studio_account_private.bootstrap_verified_owner(
    live_owner_id, bootstrap_reference
  );
END
$live_owner_bootstrap$;
